import SwiftUI
import UIKit

/// Rollcall's look: a personal memory book. Cream paper, a bookish serif (Iowan Old Style) for headings and
/// Claude's words, SF for controls, photos as white-bordered prints, and one terracotta accent.
enum Theme {
    // MARK: Colour

    /// The page.
    static let paper = dynamic(light: 0xF4ECDF, dark: 0x1C1714)
    /// Cards and fields that sit on the page.
    static let card = dynamic(light: 0xFBF6EE, dark: 0x27201B)
    static let ink = dynamic(light: 0x2B221B, dark: 0xF2E9DD)
    static let ink2 = dynamic(light: 0x6E5F52, dark: 0xB4A696)
    static let hair = dynamic(light: 0xE2D6C5, dark: 0x3B322B)
    /// Terracotta for text, icons and small marks (meets 4.5:1 on paper in both modes).
    static let clay = dynamic(light: 0xB24E33, dark: 0xE58A6B)
    /// Terracotta for filled buttons and bubbles, with `onClay` text on it.
    static let clayFill = Color(hex: 0xC2573A)
    static let onClay = Color(hex: 0xFFF8F0)
    /// The white border of a print.
    static let mat = dynamic(light: 0xFFFFFF, dark: 0xEFE6D8)
    static let matInk = Color(hex: 0x5A4A3D)
    static let tape = dynamic(light: 0xECDEBE, dark: 0xCDBE9C)
    static let warning = dynamic(light: 0x9A4A00, dark: 0xF0A75A)
    /// Placeholder behind photos that are still loading.
    static let photoWell = dynamic(light: 0xE6DBCB, dark: 0x332A24)

    // MARK: Type

    /// Iowan Old Style, scaled with Dynamic Type.
    static func serif(_ style: Font.TextStyle = .body, bold: Bool = false, italic: Bool = false) -> Font {
        let face = switch (bold, italic) {
        case (true, true): "IowanOldStyle-BoldItalic"
        case (true, false): "IowanOldStyle-Bold"
        case (false, true): "IowanOldStyle-Italic"
        case (false, false): "IowanOldStyle-Roman"
        }
        return .custom(face, size: size(style), relativeTo: style)
    }

    /// Point sizes at the default Dynamic Type setting.
    private static func size(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 23
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
    }

    // MARK: Layout and motion

    static let pad: CGFloat = 20
    static let radius: CGFloat = 16
    static let ease = Animation.spring(duration: 0.4, bounce: 0.12)

    @MainActor static func configureAppearance() {
        let ink = UIColor(Theme.ink)
        func serif(_ name: String, _ size: CGFloat, _ style: UIFont.TextStyle) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(name: name, size: size) ?? .systemFont(ofSize: size))
        }
        let large: [NSAttributedString.Key: Any] = [.font: serif("IowanOldStyle-Bold", 34, .largeTitle), .foregroundColor: ink]
        let inline: [NSAttributedString.Key: Any] = [.font: serif("IowanOldStyle-Bold", 18, .headline), .foregroundColor: ink]
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        edge.largeTitleTextAttributes = large
        edge.titleTextAttributes = inline
        let scrolled = UINavigationBarAppearance()
        scrolled.configureWithDefaultBackground()
        scrolled.backgroundColor = UIColor(Theme.paper).withAlphaComponent(0.92)
        scrolled.shadowColor = UIColor(Theme.hair)
        scrolled.largeTitleTextAttributes = large
        scrolled.titleTextAttributes = inline
        UINavigationBar.appearance().standardAppearance = scrolled
        UINavigationBar.appearance().compactAppearance = scrolled
        UINavigationBar.appearance().scrollEdgeAppearance = edge

        let tabs = UITabBarAppearance()
        tabs.configureWithDefaultBackground()
        tabs.backgroundColor = UIColor(Theme.paper).withAlphaComponent(0.94)
        tabs.shadowColor = UIColor(Theme.hair)
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(UIColor(hex: hex)) }
}

// MARK: - Photos

/// A photo filling its frame, loaded at about `pixels` on the long edge.
struct PhotoImage: View {
    let photo: DayPhoto
    var pixels: CGFloat = 400

    @State private var image: UIImage?

    var body: some View {
        Theme.photoWell
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo.isVideo {
                    Image(systemName: "video.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                        .padding(5)
                }
            }
            .clipped()
            .task(id: photo.id) {
                let loaded = await ImageLoader.image(
                    id: photo.id, pixels: CGSize(width: pixels, height: pixels), contentMode: .aspectFill)
                withAnimation(.easeOut(duration: 0.3)) { image = loaded }
            }
    }
}

/// A photo as a print: a white border with a wider bottom for a caption, a soft shadow and a slight tilt.
/// `tape` adds a strip of tape across the top.
struct PrintPhoto: View {
    let photo: DayPhoto
    var caption: String?
    var width: CGFloat = 104
    var height: CGFloat = 90
    var tilt: Double = 0
    var tape = false

    var body: some View {
        VStack(spacing: 0) {
            PhotoImage(photo: photo, pixels: max(width, height) * 3)
                .frame(width: width, height: height)
            if let caption {
                Text(caption)
                    .font(Theme.serif(.caption, italic: true))
                    .foregroundStyle(Theme.matInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: width, height: 22)
            }
        }
        .padding(.horizontal, 7)
        .padding(.top, 7)
        .padding(.bottom, caption == nil ? 7 : 2)
        .background(Theme.mat)
        .shadow(color: Color(hex: 0x3C2814).opacity(0.16), radius: 1, y: 1)
        .shadow(color: Color(hex: 0x3C2814).opacity(0.22), radius: 9, y: 7)
        .overlay(alignment: .top) {
            if tape {
                Rectangle()
                    .fill(Theme.tape.opacity(0.88))
                    .frame(width: 66, height: 20)
                    .rotationEffect(.degrees(-3))
                    .offset(y: -9)
            }
        }
        .rotationEffect(.degrees(tilt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([photo.accessibilityLabel, caption].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isImage)
    }
}

/// Photos as a scattered row of prints under some words: the evidence for what was said.
struct PrintRow: View {
    let photos: [DayPhoto]
    var width: CGFloat = 104
    var caption: (DayPhoto) -> String? = { _ in nil }
    var onSelect: (DayPhoto) -> Void

    static let tilts: [Double] = [-3, 2, -1, 2.5, -2, 1]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                    Button { onSelect(photo) } label: {
                        PrintPhoto(photo: photo, caption: caption(photo), width: width, height: width * 0.86,
                                   tilt: Self.tilts[index % Self.tilts.count])
                            .padding(.top, index % 2 == 1 ? 6 : 0)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, Theme.pad)
            .padding(.vertical, 14)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -Theme.pad)
    }
}

// MARK: - Controls

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The main action on a screen: a terracotta capsule.
struct ClayButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onClay)
            .padding(.horizontal, 22)
            .frame(minHeight: 48)
            .background(Theme.clayFill.opacity(enabled ? 1 : 0.4), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// A suggestion or secondary action: a quiet outlined capsule.
struct ChipStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hair, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A filter chip that can be on: terracotta when selected, paper card when not.
struct ToggleChipStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? Theme.onClay : Theme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(selected ? Theme.clayFill : Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.hair, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// A short label in spaced small capitals: a date over a title, or what kind of thing a card is.
struct SmallCaps: View {
    let text: String
    var color: Color = Theme.clay

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1.3)
            .foregroundStyle(color)
    }
}

/// The round send button used by every ask field.
struct SendButton: View {
    var size: CGFloat = 44
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(Theme.onClay)
                .frame(width: size, height: size)
                .background(Theme.clayFill.opacity(enabled ? 1 : 0.35), in: Circle())
        }
        .disabled(!enabled)
        .accessibilityLabel("Send")
    }
}

/// A stop's number, on the day map and beside each stop.
struct StopMark: View {
    let number: Int
    var size: CGFloat = 26

    var body: some View {
        Text("\(number)")
            .font(Theme.serif(.footnote, bold: true))
            .foregroundStyle(Theme.onClay)
            .frame(width: size, height: size)
            .background(Theme.clayFill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A round 40 pt toolbar-style button on the paper.
struct CircleIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Theme.ink)
            .frame(width: 40, height: 40)
            .background(Theme.card, in: Circle())
            .overlay(Circle().strokeBorder(Theme.hair, lineWidth: 1))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

// MARK: - Surfaces

extension View {
    /// The cream page behind a screen.
    func paper() -> some View {
        background(Theme.paper.ignoresSafeArea())
    }

    /// A card on the page.
    func card(padding: CGFloat = 16, radius: CGFloat = Theme.radius) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 1))
    }
}

/// A section title in the serif, with an optional action on the right.
struct SectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Theme.serif(.title3, bold: true))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.clay)
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}

struct Hairline: View {
    var body: some View { Theme.hair.frame(height: 1) }
}

/// An empty or blocked screen: a serif line, a sentence on what to do, and an optional action.
struct EmptyPage<Action: View>: View {
    let title: String
    let message: String
    var symbol: String?
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.clay)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(Theme.serif(.title2, bold: true))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            Text(message)
                .font(Theme.serif(.body))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            action.padding(.top, 6)
        }
        .frame(maxWidth: 340)
        .padding(.vertical, 40)
        .padding(.horizontal, Theme.pad)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyPage where Action == EmptyView {
    init(title: String, message: String, symbol: String? = nil) {
        self.init(title: title, message: message, symbol: symbol) { EmptyView() }
    }
}

extension DayPhoto {
    var accessibilityLabel: String {
        var parts = [isVideo ? "Video" : isScreenshot ? "Screenshot" : "Photo"]
        if let takenAt { parts.append(takenAt.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: ", ")
    }
}

extension String {
    /// Markdown with inline styles only (bold, italics, links), keeping line breaks.
    var inlineMarkdown: AttributedString {
        // Inline-only parsing keeps line breaks but not lists, so "- item" lines get a real bullet here.
        let text = split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.hasPrefix("- ") || line.hasPrefix("* ") ? "•  " + line.dropFirst(2) : String(line)
        }.joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Short date forms used across the app.
enum DateText {
    /// "Wednesday, August 8, 2012"
    static func long(_ date: Date) -> String { date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()) }
    /// "Wed, Aug 8, 2012"
    static func short(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }
    /// "2:52 PM"
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    /// "14 years ago", "last month"
    static func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named, unitsStyle: .wide)) }
}
