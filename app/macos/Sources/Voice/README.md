# Global Voice Mode

`ChiefVoice` provides a single workspace-level voice conversation with the selected Chief Harness. The module owns microphone permission, WebRTC, the runtime connection for the call and device teardown. Its public interface has no view, Thread selection or Harness-specific parameter.

## Use from a macOS host

Add `ChiefVoice` to the calling Swift target. Construct one session on the main actor with the workspace's connected `RuntimeClient` and retain it for the lifetime of the workspace.

```swift
import ChiefCore
import ChiefVoice

@MainActor
final class WorkspaceVoice {
    let session: GlobalVoiceSession

    init(client: RuntimeClient) {
        session = GlobalVoiceSession(client: client)
    }

    func beginConversation() { session.start() }
    func endConversation() { session.stop() }
    func toggleMicrophone() {
        session.toggleMicrophone()
    }
}
```

Bind to the observable `session.state`. Call `start()` on an explicit request from the user. On first use, macOS asks for microphone access. After a denial, the user can grant access in **System Settings → Privacy & Security → Microphone**.

| State | Meaning |
| --- | --- |
| `.idle` | Ready for an explicit start. |
| `.connecting` | Checking permission, negotiating the call or starting the audio devices. |
| `.listening` | The authenticated session, WebRTC connection, data channel and system playout are active. Input starts enabled. |
| `.stopping` | The call controls have closed. Device release and transport cancellation are in progress. |
| `.failed(let message)` | The call or its bound Chief execution failed. Present the reason. An explicit start makes a fresh attempt. |

During `.listening`, `isMicrophoneMuted` and `isRemoteSpeaking` are independent observable values. The microphone track requests communication processing on the default input and output. On macOS the duplex engine uses Apple Voice Processing I/O to reduce speaker bleed, including audio played by other apps, while continuing to capture the caller. If the device pair fails to start with platform processing allowed, Chief retries capture with WebRTC software processing for that call. The software canceller has the WebRTC playout reference only.

Muting detaches the microphone track from its negotiated RTP sender, closes the audio engine's input gate and stops recording. The receiver, output device, data channel and connection health checks stay active. Unmuting reattaches the same local track and confirms the audio device module is recording before publishing the change. WebRTC handles, device reconfiguration, callback removal and release run on a serial media queue. The main actor publishes confirmed device state and accepts further clicks while a change runs. Multiple clicks converge on the latest requested microphone state. The health check tolerates a brief engine stop while the muted device switches to playout alone. A disconnected peer or unavailable output ends the call. A continuously stopped muted engine also fails after two seconds of observation.

`isRemoteSpeaking` follows audible PCM on the negotiated remote track. The meter samples signed 16-bit audio, retains the time of the latest buffer above approximately −48 dBFS, and returns to quiet after 240 ms without audible samples. Received audio can include the voice service’s acknowledgement. Chief’s replies appear as text in the Chief conversation.

The default WebRTC audio processing module also taps the processed local capture buffer. The capture delegate is registered through the module's setter. Each audio callback measures per-buffer RMS, gates levels below approximately −48 dBFS and publishes the strongest normalized window since the last UI sample. The main actor samples every 40 ms, with faster attack than release. The UI observes separate microphone and playback levels and the held remote-speaking flag. PCM stays inside the audio callbacks. Muting clears the microphone level immediately. System volume and the level at the listener's ear are outside this measurement.

`stop()` is valid during permission, negotiation or listening. Starting again during a call preserves it. An explicit start during shutdown opens one fresh call after device and transport release. Another stop cancels the queued start. Releasing the session closes its devices. A disconnected call ends, and accepted Chief tasks continue under their own execution IDs. Stop and failure clear both media indicators. A new call starts with fresh speech ownership and an enabled microphone.

The active Chief configuration selects the target across all reading pages. The voice relay independently needs a discovered Codex installation, native ChatGPT authentication, V3 availability and provider network access. The calling bundle needs the signed microphone entitlement and purpose string. [Native relay and admission](../../../../internal/plugins/harness/codex/voice/README.md) · [Packaging](../../build/README.md#package-contents) · [Live verification](../../../../tools/e2e/README.md#global-voice)

## Verify native microphone and playout

The [headless voice property](../../../../tools/verification/pbt/headless/README.md#voice-and-transition-matrix) couples this workspace session and the real service to a controlled device peer. Generated inputs exercise overlapping clicks, cancellation at offer or answer, retired callbacks and settings changes while Chief and ordinary executions are live. The physical device checks below measure the separate WebRTC and scheduling boundary.

Resolve the macOS Swift package to install its pinned WebRTC framework. The [native probe](../../../../tools/e2e/global-voice/native.py) holds the shared desktop lease while compiling the production media files and running the probe. Its default mode reads the launch host's microphone authorization and default device availability without requesting permission or starting I/O.

```sh
python3 tools/e2e/global-voice/native.py
uv run tools/e2e/global-voice/native.py --exercise --silent --output /tmp/chief-native-voice.json
uv run tools/e2e/global-voice/restart.py --output /tmp/chief-voice-restart.json
uv run tools/e2e/global-voice/native.py --exercise --acoustic-loopback --require-input-signal --output /tmp/chief-native-acoustics.json
```

Run the exercise on a Mac with an already-authorized launch host, live input and output devices, and an available shared desktop lease. The exercise uses one local WebRTC peer and a quiet 400 Hz tone. It records CoreAudio input/output activity when startup and unmute return, and checks received microphone RTP, ceased RTP while muted, ongoing remote sound while muted, silence detection, restored capture, peer loss, reconnection and hangup. It also cancels an offer before opening either device. A 5 ms main-actor heartbeat records the longest scheduling gap during mute, unmute and hangup. A gap above 100 ms fails this hardware replay. With `--silent`, the peer sends zero-valued audio throughout. The [restart replay](../../../../tools/e2e/global-voice/restart.py) uses a silent peer and a local signaling fixture with the production runtime client and workspace session. It checks overlapping mute requests, stop during mute, coalesced starts after drain and cancellation of a queued restart.

`--acoustic-loopback` plays three local tones in random order at the existing volume. An independent room microphone observation must identify each tone above its quiet baseline and neighboring bands. A matching tone in the simultaneous decoded uplink fails the check. The probe also sends tones through WebRTC while Chief is muted and requires the room observation to identify them. This needs the default microphone within earshot of the default speaker. Missing samples or an inaudible control tone leave the measurement blocked. The JSON retains levels, timings and states. Used alone, `--require-input-signal` checks for non-silent decoded input. When combining both flags, supply a steady 2100 Hz tone near the microphone from a separate device. Start it before the local playback sequence and keep it sounding until prompted to stop. Both the room microphone and the uplink must identify that tone above the neighboring 1900 and 2300 Hz bands before and during each local playback tone.

For a transcription check on a dedicated Mac, start a signed workspace call and play a short, distinctive spoken sentence from another app. Check that playback alone adds no user request to the Chief conversation. Deliver a different phrase from an independent source near the microphone, first in quiet and then over the same playback. Check both requests for the near-end words and for any words from the playback. Repeat after muting and unmuting. The local tone probe measures frequency leakage. The separate account replay sends synthetic speech directly over WebRTC. [Native-account speech replay](../../../../tools/e2e/README.md#global-voice)
