/// Earlier and later states for undo and redo.
struct PlateHistory<State> {
    private(set) var undoStates: [State] = []
    private(set) var redoStates: [State] = []
    /// Old steps are forgotten: removed models stay in memory while a step needs them.
    var limit = 50

    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }
    var states: [State] { undoStates + redoStates }

    /// Call it before a change, with the state as it still is.
    mutating func record(_ state: State) {
        undoStates.append(state)
        if undoStates.count > limit { undoStates.removeFirst() }
        redoStates = []
    }

    /// Changes what is remembered, for example because the plate is another one now.
    mutating func update(_ change: (State) -> State) {
        undoStates = undoStates.map(change)
        redoStates = redoStates.map(change)
    }

    /// For a change nothing from before fits to.
    mutating func clear() {
        undoStates = []
        redoStates = []
    }

    /// The state to go back to. `current` is what redo brings back.
    mutating func undo(from current: State) -> State? {
        guard let state = undoStates.popLast() else { return nil }
        redoStates.append(current)
        return state
    }

    mutating func redo(from current: State) -> State? {
        guard let state = redoStates.popLast() else { return nil }
        undoStates.append(current)
        return state
    }
}
