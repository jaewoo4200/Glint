import GlintCore

nonisolated func L(_ korean: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    GlintLanguage.english ? english() : korean()
}
