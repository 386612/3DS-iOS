//
//  SkinButtonSoundPlayer.swift
//  3ds2apple
//
//  ManicEMU v1.9.0 skins may ship a single root sound.caf used for their button
//  presses. The player keeps one AVAudioPlayer per file (cached by URL) so a
//  press does not decode the CAF every time; it never changes the audio session
//  category, so the game audio keeps its own configuration.
//

import AVFoundation
import Foundation

final class SkinButtonSoundPlayer {
    static let shared = SkinButtonSoundPlayer()

    private var cachedURL: URL?
    private var player: AVAudioPlayer?

    /// Plays the skin button sound, preparing it on first use.
    func play(url: URL) {
        if cachedURL != url || player == nil {
            prepare(url: url)
        }
        guard let player else { return }
        player.currentTime = 0
        player.play()
    }

    private func prepare(url: URL) {
        cachedURL = url
        player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        player?.volume = 0.85
    }

    /// Stops and releases the cached player (skin removed/disabled).
    func stop() {
        player?.stop()
        player = nil
        cachedURL = nil
    }
}
