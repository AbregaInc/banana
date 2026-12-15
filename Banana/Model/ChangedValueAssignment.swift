import Combine

extension Publisher where Output: Equatable, Failure == Never {
    func assignChanges<Root: AnyObject>(to keyPath: ReferenceWritableKeyPath<Root, Output>, on root: Root) -> AnyCancellable {
        sink { [weak root] value in
            guard let root, root[keyPath: keyPath] != value else { return }
            root[keyPath: keyPath] = value
        }
    }
}
