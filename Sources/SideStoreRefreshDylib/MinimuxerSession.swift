import Foundation
import Minimuxer

actor MinimuxerSession {
    private var started = false

    func ensureStarted(pairingFileContent: String, mountPath: String) async throws {
        if started { return }

        _ = Minimuxer.shared.set(MinimuxerParams(
            backend: .idevice,
            remotePairingPort: 49152,
            deviceProbeTimeout: 1500
        ))
        do {
            try await Minimuxer.shared.core.start(
                pairingFile: pairingFileContent,
                mountPath: mountPath,
                preferred: nil
            )
            started = true
        } catch {
            throw RenewalError.device(String(describing: error))
        }
    }

    func fetchUDID() async throws -> String {
        do {
            return try await Minimuxer.shared.core.fetchUDID()
        } catch {
            throw RenewalError.device(String(describing: error))
        }
    }

    func install(profile: Data) async throws {
        do {
            try await Minimuxer.shared.core.installProvisioningProfile(profile: profile)
        } catch {
            throw RenewalError.device(String(describing: error))
        }
    }
}
