import Foundation
import Combine
import TanosiCore

/// Only preference bits/revisions are stored; no request text or calendar data.
@MainActor final class PhoneToolWriteConsent:ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var saveFailed = false
    private let defaults:UserDefaults
    private let persist:(UserDefaults)->Bool
    init(defaults:UserDefaults = .standard,persist:@escaping (UserDefaults)->Bool = {$0.synchronize()}) {self.defaults=defaults;self.persist=persist}
    private func key(_ capability:MainToolWriteConsent.Capability)->String {"tanoci.tool-write-consent.v1."+capability.rawValue}
    private func read(_ capability:MainToolWriteConsent.Capability)->(Bool,UInt64) {
        guard let row=defaults.dictionary(forKey:key(capability)),let allowed=row["allowed"] as? Bool,
              let text=row["revision"] as? String,let revision=UInt64(text) else {return (false,0)}
        return (allowed,revision)
    }
    lazy var state=MainToolWriteConsent(readAllowed:{[weak self] in self?.read($0).0 ?? false},
        readRevision:{[weak self] in self?.read($0).1 ?? 0},writeChoice:{[weak self] capability,allowed,revision in
            guard let self else{return false}
            self.defaults.set(["allowed":allowed,"revision":String(revision)],forKey:self.key(capability))
            let saved=self.persist(self.defaults)
            if !saved {
                self.defaults.set(["allowed":false,"revision":String(revision)],forKey:self.key(capability))
                _ = self.persist(self.defaults)
            }
            return saved && self.read(capability).0 == allowed && self.read(capability).1 == revision
        })
    func allowed(_ capability:MainToolWriteConsent.Capability)->Bool {state.allowed(capability)}
    func choose(_ capability:MainToolWriteConsent.Capability,allow:Bool) {
        saveFailed = !state.choose(capability,allow:allow);revision += 1
    }
}
