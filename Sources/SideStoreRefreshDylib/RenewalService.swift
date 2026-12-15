import Foundation
import UIKit
import SideSign

final class RenewalService {
    private let defaultKeychainService = "sidestore.refresh"
    private let defaultAnisetteServer = "https://ani.sidestore.io"
    private let defaultXcodeVersion = "26.0 (26A242)"
    private let gate: TwoFactorGate
    private let device: MinimuxerSession

    init(gate: TwoFactorGate, device: MinimuxerSession) {
        self.gate = gate
        self.device = device
    }

    private func keychain(for request: RenewalRequest) -> KeychainStore {
        KeychainStore(service: request.keychainService ?? defaultKeychainService)
    }

    private func anisetteServer(_ request: RenewalRequest) -> URL {
        URL(string: request.anisetteServer ?? defaultAnisetteServer)
            ?? URL(string: defaultAnisetteServer)!
    }

    private func xcodeVersion(_ request: RenewalRequest) -> String {
        request.xcodeVersion ?? defaultXcodeVersion
    }

    /// Fetches a one-time Anisette bundle and persists its rotating state.
    private func fetchAnisette(_ request: RenewalRequest) async throws -> AnisetteData {
        let keychain = keychain(for: request)
        let identifierString: String
        if let existing = try keychain.readString("anisette_identifier") {
            identifierString = existing
        } else {
            identifierString = UUID().uuidString
            try keychain.write(identifierString, for: "anisette_identifier")
        }
        let identifier = UUID(uuidString: identifierString) ?? UUID()
        let existingBlob = try keychain.read("anisette_adi")
        let result = try await AnisetteDataManager.shared.fetchAnisetteData(
            mode: .remote(server: anisetteServer(request)),
            identifier: identifier,
            existingAdiBlob: existingBlob
        )
        if let freshBlob = result.newAdiBlob {
            try keychain.write(freshBlob, for: "anisette_adi")
        }
        return result.data
    }

    private func refreshedSession(from old: Session, request: RenewalRequest) async throws -> Session {
        Session(
            dsid: old.dsid,
            authToken: old.authToken,
            anisetteData: try await fetchAnisette(request),
            xcodeVersion: xcodeVersion(request),
            machinePassword: old.machinePassword,
            creationDate: old.creationDate,
            expirationDate: old.expirationDate,
            timeToLive: old.timeToLive
        )
    }

    // MARK: Login

    func login(
        _ request: RenewalRequest,
        emit: @escaping @Sendable ([String: Any]) -> Void
    ) async {
        do {
            guard let appleID = request.appleID, !appleID.isEmpty,
                  let password = request.password, !password.isEmpty
            else { throw RenewalError.invalidRequest("apple_id and password are required.") }

            let keychain = keychain(for: request)
            let anisette = try await fetchAnisette(request)
            emit(["event": "progress", "step": "apple_authenticate"])

            let auth = try await DeveloperPortal.shared.authenticate(
                appleID: appleID,
                password: password,
                anisetteData: anisette,
                xcodeVersion: xcodeVersion(request),
                verificationHandler: { [gate] challenge in
                    try await gate.waitForUser(challenge, emit: emit)
                }
            )

            let teams = try await DeveloperPortal.shared.fetchTeams(
                for: auth.account,
                session: auth.session
            )
            guard let team = selectTeam(teams, requested: request.teamID) else {
                throw RenewalError.noTeam
            }

            let encoded = try JSONEncoder().encode(auth)
            try keychain.write(encoded, for: "auth")
            try keychain.write(team.identifier, for: "team_id")
            if request.savePassword == true {
                try keychain.write(password, for: "apple_password")
            } else {
                try keychain.delete("apple_password")
            }

            emit([
                "event": "login_result",
                "ok": true,
                "apple_id": appleID,
                "team_id": team.identifier,
                "teams": teams.map {
                    [
                        "team_id": $0.identifier,
                        "name": $0.name,
                        "type": $0.type.displayName,
                    ]
                },
            ])
        } catch {
            emit([
                "event": "login_result",
                "ok": false,
                "error": String(describing: error),
            ])
        }
    }

    private func selectTeam(_ teams: [Team], requested: String?) -> Team? {
        if let requested, let match = teams.first(where: { $0.identifier == requested }) {
            return match
        }
        if teams.count == 1 { return teams[0] }
        return teams.first(where: { $0.type == .free }) ?? teams.first
    }

    // MARK: Profile-only refresh

    func refresh(
        _ request: RenewalRequest,
        emit: @escaping @Sendable ([String: Any]) -> Void
    ) async {
        do {
            let keychain = keychain(for: request)
            guard let authData = try keychain.read("auth") else {
                throw RenewalError.notAuthenticated
            }
            let auth = try JSONDecoder().decode(AuthSession.self, from: authData)
            let session = try await refreshedSession(from: auth.session, request: request)

            guard let bundleID = request.bundleID ?? Bundle.main.bundleIdentifier else {
                throw RenewalError.invalidRequest("bundle_id is missing and Bundle.main has none.")
            }
            let cachedTeamID = try keychain.readString("team_id")
            guard let teamID = request.teamID ?? cachedTeamID else {
                throw RenewalError.invalidRequest("team_id is missing; log in or pass team_id.")
            }

            let portal = DeveloperPortal.shared
            emit(["event": "progress", "step": "fetch_team"])
            let teams = try await portal.fetchTeams(for: auth.account, session: session)
            guard let team = teams.first(where: { $0.identifier == teamID }) else {
                throw RenewalError.noTeam
            }

            let install = request.install ?? true
            var udid = request.udid
            if install {
                let pairing = try pairingFileContent(request)
                let mountPath = request.mountPath
                    ?? FileManager.default.temporaryDirectory.appendingPathComponent("sidestore-refresh").path
                try? FileManager.default.createDirectory(atPath: mountPath, withIntermediateDirectories: true)
                emit(["event": "progress", "step": "start_device_connection"])
                try await device.ensureStarted(pairingFileContent: pairing, mountPath: mountPath)
                if udid == nil {
                    emit(["event": "progress", "step": "fetch_udid"])
                    udid = try await device.fetchUDID()
                }
            } else if udid == nil || udid?.isEmpty == true {
                throw RenewalError.invalidRequest("udid is required when install is false.")
            }
            guard let udid, !udid.isEmpty else { throw RenewalError.invalidRequest("udid is empty.") }

            let deviceType = resolveDeviceType(request.deviceType)
            emit(["event": "progress", "step": "ensure_device"])
            let devices = try await portal.fetchDevices(for: team, session: session)
            if !devices.contains(where: { $0.identifier.caseInsensitiveCompare(udid) == .orderedSame }) {
                _ = try await portal.registerDevice(
                    name: request.deviceName ?? UIDevice.current.name,
                    identifier: udid,
                    type: deviceType,
                    team: team,
                    session: session
                )
            }

            emit(["event": "progress", "step": "find_app_id"])
            let appIDs = try await portal.fetchAppIDs(for: team, session: session)
            guard let appID = appIDs.first(where: {
                $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame
            }) else {
                throw RenewalError.appIDNotFound(bundleID)
            }

            emit(["event": "progress", "step": "download_profile"])
            let profile = try await portal.downloadProvisioningProfile(
                for: appID,
                isTeamProfile: true,
                deviceType: deviceType,
                team: team,
                session: session
            )

            guard profile.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame else {
                throw RenewalError.invalidProfile("bundle identifier mismatch")
            }
            guard profile.teamIdentifier == team.identifier else {
                throw RenewalError.invalidProfile("team identifier mismatch")
            }
            guard profile.expirationDate > Date() else {
                throw RenewalError.invalidProfile("already expired")
            }
            if !profile.deviceIDs.isEmpty && !profile.deviceIDs.contains(where: {
                $0.caseInsensitiveCompare(udid) == .orderedSame
            }) {
                throw RenewalError.invalidProfile("this iPhone is not in the profile")
            }

            if install {
                emit(["event": "progress", "step": "install_profile"])
                try await device.install(profile: profile.data)
            }

            var result: [String: Any] = [
                "event": "refresh_result",
                "ok": true,
                "bundle_id": bundleID,
                "team_id": team.identifier,
                "profile_uuid": profile.uuid.uuidString,
                "profile_expires_at": Int(profile.expirationDate.timeIntervalSince1970),
                "installed": install,
            ]
            if !install {
                result["profile_base64"] = profile.data.base64EncodedString()
            }
            emit(result)
        } catch {
            emit([
                "event": "refresh_result",
                "ok": false,
                "error": String(describing: error),
            ])
        }
    }

    private func pairingFileContent(_ request: RenewalRequest) throws -> String {
        if let content = request.pairingFileContent, !content.isEmpty {
            return content
        }
        if let path = request.pairingFilePath, !path.isEmpty {
            return try String(contentsOfFile: path, encoding: .utf8)
        }
        throw RenewalError.invalidRequest("pairing_file_content or pairing_file_path is required.")
    }

    private func resolveDeviceType(_ value: String?) -> DeviceType {
        switch (value ?? "").lowercased() {
        case "ipad": return .iPad
        case "tvos", "appletv": return .appleTV
        case "watch", "watchos": return .appleWatch
        case "vision", "visionos": return .visionPro
        case "mac", "macos": return .mac
        default: return .iPhone
        }
    }
}
