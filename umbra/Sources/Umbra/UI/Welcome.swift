import SwiftUI
import AppKit

/// The app's mark: a total eclipse. A black disc with the corona escaping around it.
struct EclipseMark: View {
    var size: CGFloat = 180
    @State private var turn = false

    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [Color(red: 1, green: 0.62, blue: 0.25), Color(red: 1, green: 0.3, blue: 0.5),
                                               Color(red: 0.5, green: 0.4, blue: 1), Color(red: 0.25, green: 0.75, blue: 1),
                                               Color(red: 1, green: 0.62, blue: 0.25)], center: .center))
                .frame(width: size * 0.78, height: size * 0.78)
                .blur(radius: size * 0.16)
                .rotationEffect(.degrees(turn ? 360 : 0))
                .opacity(0.9)
            Circle()
                .strokeBorder(AngularGradient(colors: [.white, Color(red: 1, green: 0.8, blue: 0.6), .white.opacity(0.4), Color(red: 0.7, green: 0.8, blue: 1), .white],
                                              center: .center), lineWidth: size * 0.012)
                .frame(width: size * 0.66, height: size * 0.66)
                .blur(radius: size * 0.006)
                .rotationEffect(.degrees(turn ? -360 : 0))
            Circle()
                .fill(Color.black)
                .frame(width: size * 0.64, height: size * 0.64)
            Circle()
                .fill(Color.white)
                .frame(width: size * 0.05, height: size * 0.05)
                .blur(radius: size * 0.02)
                .offset(x: size * 0.23, y: -size * 0.23)
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 48).repeatForever(autoreverses: false)) { turn = true }
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var appeared = false

    var body: some View {
        let recents = model.prefs.s.recentLibraries.filter { FileOps.isDirectory(URL(fileURLWithPath: $0)) }
        ZStack {
            WindowDragArea()
            VStack(spacing: 0) {
                EclipseMark(size: 190)
                    .scaleEffect(appeared ? 1 : 0.8)
                    .opacity(appeared ? 1 : 0)
                Text("Umbra")
                    .font(.system(size: 54, weight: .bold))
                    .kerning(-1.5)
                    .foregroundStyle(Theme.text)
                    .padding(.top, 6)
                Text("A pure black home for your photos.")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.text2)
                    .padding(.top, 4)
                HStack(spacing: 12) {
                    Button {
                        model.chooseLibrary()
                    } label: {
                        HStack(spacing: 8) {
                            Text("Choose a Folder…")
                            Text("↩").opacity(0.5)
                        }
                    }
                    .buttonStyle(PillButtonStyle(prominent: true, accent: .white))
                    Button("Create “Umbra Library” in Pictures") { model.createDefaultLibrary() }
                        .buttonStyle(PillButtonStyle())
                }
                .padding(.top, 34)
                Text("Pick any folder, or drop one here. It becomes your library: photos and videos inside it show up at once, and albums are simply the folders within.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 430)
                    .padding(.top, 18)
                if !recents.isEmpty {
                    VStack(spacing: 4) {
                        Text("RECENT")
                            .font(.system(size: 10.5, weight: .semibold))
                            .kerning(0.8)
                            .foregroundStyle(Theme.text3)
                            .padding(.bottom, 4)
                        ForEach(recents.prefix(4), id: \.self) { path in
                            RecentRow(path: path)
                        }
                    }
                    .padding(.top, 34)
                }
            }
            .offset(y: appeared ? 0 : 14)
            .opacity(appeared ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.8, dampingFraction: 0.8).delay(0.1)) { appeared = true }
        }
    }
}

private struct RecentRow: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.text2)
            Text((path as NSString).lastPathComponent)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 12))
                .foregroundStyle(Theme.text3)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.text3)
                .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 14)
        .frame(width: 400, height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.1 : 0.05)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.openLibrary(at: URL(fileURLWithPath: path)) }
        .animation(Theme.fade, value: hover)
    }
}
