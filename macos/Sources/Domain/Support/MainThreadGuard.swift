import Dispatch

/// Debug-only guard verifying that non-rendering work never executes on the main thread.
package func assertNotMainThread(
    _ context: StaticString = #function,
    file: StaticString = #fileID,
    line: UInt = #line
) {
    #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
    #endif
}
