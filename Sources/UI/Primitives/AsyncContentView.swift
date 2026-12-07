package import Domain
package import SwiftUI

package struct AsyncContentView<
    Value: Equatable & Sendable,
    Failure: Equatable & Sendable,
    InitialContent: View,
    LoadingContent: View,
    SuccessContent: View,
    FailureContent: View
>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    private let state: AsyncState<Value, Failure>
    private let initial: () -> InitialContent
    private let loading: (String?) -> LoadingContent
    private let success: (Value, LoadMetadata) -> SuccessContent
    private let failure: (Failure, Value?, RetryDescriptor) -> FailureContent

    package init(
        state: AsyncState<Value, Failure>,
        @ViewBuilder initial: @escaping () -> InitialContent,
        @ViewBuilder loading: @escaping (String?) -> LoadingContent,
        @ViewBuilder success: @escaping (Value, LoadMetadata) -> SuccessContent,
        @ViewBuilder failure: @escaping (Failure, Value?, RetryDescriptor) -> FailureContent
    ) {
        self.state = state
        self.initial = initial
        self.loading = loading
        self.success = success
        self.failure = failure
    }

    package var body: some View {
        ZStack {
            switch state {
            case .initial:
                initial()
                    .transition(.opacity)
            case .loading(let message):
                loading(message)
                    .transition(.opacity)
            case .success(let value, let metadata):
                success(value, metadata)
                    .transition(.opacity)
            case .failure(let error, let previous, let retry):
                failure(error, previous, retry)
                    .transition(.opacity)
            }
        }
        .animation(Motion.resolve(Motion.stateCrossfade, reduceMotion: effectiveReduceMotion), value: stateKey)
    }

    private var stateKey: Int {
        switch state {
        case .initial: 0
        case .loading: 1
        case .success: 2
        case .failure: 3
        }
    }
}
