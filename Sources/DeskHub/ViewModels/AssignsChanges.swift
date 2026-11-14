import Foundation

/// For view models that re-read the system every second: assigning only when a value changed
/// means an unchanged refresh notifies no observer and redraws nothing.
@MainActor
protocol AssignsChanges: AnyObject {}

extension AssignsChanges {
    func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<Self, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}
