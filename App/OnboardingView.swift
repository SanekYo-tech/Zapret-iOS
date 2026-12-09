import SwiftUI

/// Three quiet screens on first launch. The app is usable without them, so
/// Skip is as visible as Continue.
struct OnboardingView: View {
    @AppStorage("onboardingDone") private var done = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    private struct Page: Identifiable {
        let id: Int
        let symbol: String
        let title: LocalizedStringKey
        let body: LocalizedStringKey
    }

    private let pages: [Page] = [
        Page(id: 0,
             symbol: "shield.lefthalf.filled",
             title: "A local VPN, not a server",
             body: "Zapret starts a VPN on this iPhone and changes only the traffic the filter inspects. Nothing is sent to a server."),
        Page(id: 1,
             symbol: "slider.horizontal.3",
             title: "A strategy for your provider",
             body: "Split, disorder, TLS records: choose a ready-made strategy or let Find a Strategy test them against your sites."),
        Page(id: 2,
             symbol: "globe",
             title: "Sites, lists, and UDP",
             body: "Add the sites you need, turn on Flowseal's lists, and keep QUIC, Discord voice, and games working through the built-in UDP relay."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Skip") { done = true }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Skip the introduction")
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.sm)

            TabView(selection: $page) {
                ForEach(pages) { page in
                    ScrollView {
                        VStack(spacing: Space.xl) {
                            Spacer(minLength: Space.xl)
                            Image(systemName: page.symbol)
                                .font(.system(size: 54, weight: .medium))
                                .foregroundStyle(Palette.accentText)
                                .frame(width: 120, height: 120)
                                .background(Palette.accent.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                                .accessibilityHidden(true)
                            VStack(spacing: Space.md) {
                                Text(page.title)
                                    .font(.title2.weight(.bold))
                                    .multilineTextAlignment(.center)
                                Text(page.body)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: 460)
                            Spacer(minLength: Space.xl)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Space.xxl)
                    }
                    .tag(page.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                if page < pages.count - 1 {
                    withAnimation(reduceMotion ? nil : .snappy) { page += 1 }
                } else {
                    done = true
                }
            } label: {
                Group {
                    if page == pages.count - 1 {
                        Text("Start")
                    } else {
                        Text("Continue")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .frame(maxWidth: 460)
            .padding(.horizontal, Space.margin)
            .padding(.bottom, Space.lg)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }
}
