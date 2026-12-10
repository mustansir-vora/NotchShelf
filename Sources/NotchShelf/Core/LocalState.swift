import SwiftUI

/// Drop-in replacement for SwiftUI's `@State`.
///
/// In the macOS 27 SDK `@State` is implemented as a macro whose compiler plugin ships only
/// with full Xcode, so a Command Line Tools-only build can't expand it. This wrapper stores
/// the value in a `@StateObject` instead, which needs no macro.
@propertyWrapper
struct LocalState<Value>: DynamicProperty {
    final class Box: ObservableObject {
        @Published var value: Value
        init(_ value: Value) { self.value = value }
    }

    @StateObject private var box: Box

    init(wrappedValue: Value) {
        _box = StateObject(wrappedValue: Box(wrappedValue))
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }

    var projectedValue: Binding<Value> { $box.value }
}
