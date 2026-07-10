import CoreAudio
import Foundation

/// Pure bundle-identifier matching shared by app discovery and tap sessions:
/// a process belongs to an app when its bundle ID is the app's own or a
/// `.`-separated helper of it (e.g. `com.google.Chrome.helper`).
enum BundleIDMatcher {
    static func matches(processBundleID: String, appBundleID: String) -> Bool {
        processBundleID == appBundleID
            || processBundleID.hasPrefix(appBundleID + ".")
    }

    static func ownsAny(_ appBundleID: String, in processBundleIDs: Set<String>) -> Bool {
        processBundleIDs.contains {
            matches(processBundleID: $0, appBundleID: appBundleID)
        }
    }

    static func objectIDs(
        for appBundleID: String,
        in processBundleIDsByObjectID: [AudioObjectID: String]
    ) -> Set<AudioObjectID> {
        Set(processBundleIDsByObjectID.compactMap { objectID, processBundleID in
            matches(processBundleID: processBundleID, appBundleID: appBundleID)
                ? objectID
                : nil
        })
    }

    static func membershipChanged(
        previous: Set<AudioObjectID>,
        current: Set<AudioObjectID>
    ) -> Bool {
        previous != current
    }
}

/// Source of the current HAL process-object → bundle-ID map, faked in unit
/// tests so session-membership decisions are testable without Core Audio.
protocol AudioProcessCataloging {
    func bundleIDsByObjectID() -> [AudioObjectID: String]
}

/// Live catalog reading the HAL process list.
struct SystemAudioProcessCatalog: AudioProcessCataloging {
    func bundleIDsByObjectID() -> [AudioObjectID: String] {
        let objects = (try? AudioObjectID.audioProcessList()) ?? []
        return Dictionary(uniqueKeysWithValues: objects.compactMap { objectID in
            objectID.processBundleID.map { (objectID, $0) }
        })
    }
}

/// Decides what should happen to one app's tap session given the processes
/// currently registered with the HAL.
struct SessionMembershipPlanner {
    enum Decision: Equatable {
        /// The tapped process set is unchanged; leave the session running.
        case keep
        /// Helpers appeared or exited; recreate the tap over this set.
        case rebuild(Set<AudioObjectID>)
        /// The app has no audio processes left; release the session.
        case teardown
    }

    private let catalog: any AudioProcessCataloging

    init(catalog: any AudioProcessCataloging) {
        self.catalog = catalog
    }

    func decision(for bundleID: String, previous: Set<AudioObjectID>) -> Decision {
        let current = BundleIDMatcher.objectIDs(for: bundleID, in: catalog.bundleIDsByObjectID())
        if current.isEmpty {
            return .teardown
        }
        if BundleIDMatcher.membershipChanged(previous: previous, current: current) {
            return .rebuild(current)
        }
        return .keep
    }
}
