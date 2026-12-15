
extension MacMessageBubble {
    func showingReactionButton() -> Self {
        var view = self
        view._hovering = State(initialValue: true)
        return view
    }
}

extension MacPollView {
    func editingBallot(_ choices: Set<String>) -> Self {
        var view = self
        view._draft = State(initialValue: choices)
        return view
    }
}

extension WhatsAppVoiceNote {
    func previewRecording(file: URL?, recording: Bool) -> Self {
        var view = self
        view._file = State(initialValue: file)
        view._recording = State(initialValue: recording)
        return view
    }
}

extension MacWhatsAppAttachment {
    func previewPlayback(_ file: URL) -> Self {
        var view = self
        let player = AVPlayer(url: file)
        player.isMuted = true
        view._player = State(initialValue: player)
        return view
    }
}
