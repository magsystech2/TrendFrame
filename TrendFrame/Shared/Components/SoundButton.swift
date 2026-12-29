import AVFoundation
import SwiftUI

/// Turns a preview's sound on or off. Previews start silent.
struct SoundButton: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: isOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.6), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sound")
        .accessibilityValue(isOn ? "On" : "Off")
        .onChange(of: isOn, initial: false) { _, on in
            // Never two tunes at once. If this went off because a tune was picked, that one needs the sound now.
            if on { TunePlayer.shared.stop() } else if TunePlayer.shared.playing != nil { return }
            Self.listen(on)
        }
        .onDisappear { if isOn { isOn = false; Self.listen(false) } }
    }

    /// Asked for, it is heard even with the silent switch on. Otherwise the user's music plays on.
    static func listen(_ on: Bool) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(on ? .playback : .ambient)
        if !on { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
