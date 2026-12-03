import ChiefPluginUI
import SwiftUI

extension EnvironmentValues {
    @Entry var dispatchBreath: Double = 0
}

private let dispatchShaders = NativeResources.bundle.url(forResource: "DispatchWave-macosx", withExtension: "metallib")
    .map { ShaderLibrary(url: $0) }

struct NativeMokuDispatchInk<Artwork: View>: View {
    let message: NativeMokuTalkMessage
    let size: CGSize
    let accent: Color
    @ViewBuilder var artwork: (NativeMokuTalkMessage) -> Artwork
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        NativeMokuDispatchTimeline(messageID: message.id) { frame in
            if !reduced, let shaders = dispatchShaders {
                let progress = frame?.progress ?? 1
                // Both fitted glyph surfaces stay mounted so the first receipt frame already has ink.
                ZStack {
                    Rectangle().fill(shaders.dispatchField(.float2(size), .float(progress),
                        .float(NativeMokuCapsuleLayout.cornerRadius), .color(accent)))
                    movingInk(frame?.pending ?? message, progress: progress, incoming: false, shaders: shaders,
                              breath: frame?.breath ?? 0)
                    movingInk(frame?.receipt ?? message, progress: progress, incoming: true, shaders: shaders)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(NativeMokuCapsuleLayout.shape)
                .accessibilityRepresentation { artwork(message) }
            } else {
                artwork(message)
                    .frame(width: size.width, height: size.height, alignment: .leading)
                    .overlay {
                        if frame?.receipt?.dispatch?.phase == .started {
                            NativeMokuCapsuleLayout.shape.strokeBorder(accent.opacity(0.55), lineWidth: 1)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
        }
    }

    private func movingInk(_ notice: NativeMokuTalkMessage, progress: Double, incoming: Bool,
                           shaders: ShaderLibrary, breath: Double = 0) -> some View {
        artwork(notice)
            .environment(\.dispatchBreath, breath)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .compositingGroup()
            .layerEffect(shaders.dispatchInk(.float2(size), .float(progress), .float(incoming ? 1 : 0), .color(accent)),
                         maxSampleOffset: CGSize(width: 14, height: 6))
    }
}
