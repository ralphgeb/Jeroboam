import SwiftUI
import PhotosUI

/// "About you": name, photo and a few details, kept on the device.
enum UserProfile {
    static var photoURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("avatar.jpg")
    }
    static func savePhoto(_ image: UIImage) {
        let side: CGFloat = 512
        let s = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        try? img.jpegData(compressionQuality: 0.85)?.write(to: photoURL, options: .atomic)
    }
    static func removePhoto() { try? FileManager.default.removeItem(at: photoURL) }
    static func photo() -> UIImage? { UIImage(contentsOfFile: photoURL.path) }
}

/// Round profile picture (or initials) that opens Profile & settings.
struct AvatarButton: View {
    var size: CGFloat = 30
    /// On the Duo one profile button sits above the tabs; pages leave theirs out (see RootView).
    var ignoreRail = false
    @Environment(\.hasRail) private var hasRail
    @AppStorage("jero.avatarVersion") private var version = 0
    @AppStorage("jero.name") private var name = ""
    @State private var showProfile = false

    var body: some View {
        // on the Duo the one profile button is drawn by RootView; pages keep a gap where it sits
        if hasRail && !ignoreRail { Color.clear.frame(width: size, height: size) } else { button }
    }

    private var button: some View {
        Button { showProfile = true } label: { Avatar(size: size, version: version, name: name) }
            .accessibilityLabel("Profile and settings")
            .modifier(ProfilePresenter(show: $showProfile))
            .onAppear {
                #if DEBUG
                if DebugScreens.screen == "profile" && !AvatarButton.debugShown {
                    AvatarButton.debugShown = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showProfile = true }
                }
                #endif
            }
    }
    #if DEBUG
    static var debugShown = false
    #endif
}

/// The profile opens as a sheet on a phone, and as a full page in the Duo's page area (with the tab column still in view).
private struct ProfilePresenter: ViewModifier {
    @Binding var show: Bool
    @Environment(\.hasRail) private var hasRail
    func body(content: Content) -> some View {
        if hasRail { content.railCover(isPresented: $show) { ProfileView() } }
        else { content.sheet(isPresented: $show) { ProfileView() } }
    }
}

struct Avatar: View {
    var size: CGFloat
    var version: Int = 0
    var name: String = ""
    var body: some View {
        Group {
            if let img = UserProfile.photo() {
                Image(uiImage: img).resizable().scaledToFill()
            } else if let initial = name.trimmingCharacters(in: .whitespaces).first {
                Text(String(initial).uppercased()).font(.jero(size: size * 0.45, weight: .semibold)).foregroundStyle(Palette.onWine)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.wine)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.48)).foregroundStyle(Palette.inkSoft)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.cardAlt)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Palette.line, lineWidth: 0.5))
        .id(version)
    }
}

/// Editable "About you" card used in Profile.
struct AboutYouSection: View {
    @AppStorage("jero.avatarVersion") private var version = 0
    @AppStorage("jero.name") private var name = ""
    @AppStorage("jero.ageRange") private var age = ""
    @AppStorage("jero.experience") private var experience = ""
    @AppStorage("jero.country") private var country = ""
    @AppStorage("jero.favorite") private var favorite = ""
    @State private var item: PhotosPickerItem? = nil
    @State private var open = false
    @State private var picking = false
    @State private var viewing = false
    @State private var crop: CropItem? = nil

    static func countries(including current: String) -> [String] {
        var names = Set(Locale.Region.isoRegions.compactMap { r -> String? in
            guard r.subRegions.isEmpty, r.identifier.count == 2 else { return nil }
            return Locale.current.localizedString(forRegionCode: r.identifier)
        })
        if !current.isEmpty { names.insert(current) }
        return [""] + names.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                // tap the picture to see it; the camera badge chooses a new one (cropped to a square)
                ZStack(alignment: .bottomTrailing) {
                    Button {
                        if UserProfile.photo() != nil { viewing = true } else { picking = true }
                    } label: { Avatar(size: 76, version: version, name: name) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UserProfile.photo() != nil ? "Your picture" : "Add a picture")
                    Button { picking = true } label: {
                        Image(systemName: "camera.fill").font(.system(size: 11)).foregroundStyle(Palette.onWine)
                            .frame(width: 24, height: 24).background(Circle().fill(Palette.wine))
                            .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose a picture")
                }
                .photosPicker(isPresented: $picking, selection: $item, matching: .images)
                .fullScreenCover(isPresented: $viewing) {
                    if let img = UserProfile.photo() { PhotoViewer(image: img) }
                }
                .fullScreenCover(item: $crop) { c in
                    SquareCropView(image: c.image) { square in
                        UserProfile.savePhoto(square)
                        version += 1
                        CloudSync.shared.profileChanged()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Your name", text: $name).font(.system(size: 20, weight: .semibold))
                    Text(experience.isEmpty ? "Tell us a little about you" : experience)
                        .font(.system(size: 13)).foregroundStyle(Palette.inkSoft)
                    if UserProfile.photo() != nil {
                        Button("Remove photo") { UserProfile.removePhoto(); version += 1 }
                            .font(.system(size: 12.5)).foregroundStyle(Palette.inkFaint)
                    }
                }
            }
            GroupCard {
                Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
                    HStack {
                        Image(systemName: "person.text.rectangle").foregroundStyle(Palette.wine)
                        Text("About you").font(.jero(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.inkSoft).rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    Hairline()
                    pickerRow("Age", $age, ["", "18–24", "25–34", "35–44", "45–54", "55–64", "65+"])
                    pickerRow("Experience", $experience, ["", "Just starting", "Enthusiast", "Studying WSET 1", "Studying WSET 2",
                                                                "Studying WSET 3", "Trade professional", "Sommelier"])
                    pickerRow("Favorite style", $favorite, ["", "Crisp whites", "Rich whites", "Rosé", "Light reds", "Bold reds",
                                                            "Sparkling", "Sweet & fortified"])
                    pickerRow("Country", $country, Self.countries(including: country))
                    // iCloud sync, label photos and AI, in the same plain rows as above
                    AccountCard()
                }
            }
        }
        // your country sets the currency prices are shown in (it can still be changed in Settings)
        .onChange(of: country) { _, c in
            if let code = Currency.forCountry(named: c), Currency.choices.contains(code) { Currency.code = code }
        }
        .onChange(of: item) { _, it in
            guard let it else { return }
            Task {
                if let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    crop = CropItem(image: img)
                }
                item = nil
            }
        }
    }

    private func pickerRow(_ title: String, _ value: Binding<String>, _ options: [String], last: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.jero(size: 15)).foregroundStyle(Palette.ink).fixedSize()
            Spacer(minLength: 8)
            Menu {
                Picker(title, selection: value) {
                    ForEach(options, id: \.self) { Text($0.isEmpty ? "Not set" : $0).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(value.wrappedValue.isEmpty ? "Not set" : value.wrappedValue)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
                }
                .font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .overlay(alignment: .bottom) { if !last { Hairline().padding(.leading, 14) } }
    }
}

struct CollapsingPage<Content: View>: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    var showStatus = false
    @ViewBuilder let content: Content
    @State private var collapse: CGFloat = 0
    @Environment(\.isWide) private var isWide

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Color.clear.frame(height: 0).id("pageTop")
                ScreenHeader(eyebrow: eyebrow, title: title, subtitle: subtitle)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("collapsingPage")).minY } action: { y in
                        let p = min(1, max(0, (-12 - y) / 50))
                        if abs(p - collapse) > 0.01 { collapse = p; HeaderState.shared.collapsed[title] = p > 0.5 }
                    }
                content
            }
            .padding(.horizontal, Metrics.margin)
        }
        .coordinateSpace(name: "collapsingPage")
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) { bar }
        .onReceive(NotificationCenter.default.publisher(for: .tabScrollTop)) { n in
            guard (n.object as? String) == title else { return }
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("pageTop", anchor: .top) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .debugScrollTo)) { n in
            if let id = n.object as? String { proxy.scrollTo(id, anchor: .top) }
        }
        }
    }

    private var bar: some View {
        ZStack {
            if showStatus {
                TopStatusBar()
                    .opacity(1 - collapse)
                    .offset(y: -6 * collapse)
                    .allowsHitTesting(collapse < 0.5)
            }
            HStack {
                Text(title).font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    .opacity(collapse).offset(y: 6 * (1 - collapse))
                Spacer(minLength: 8)
                // streak and XP stay in view while you scroll, next to your picture
                if !showStatus || collapse > 0.5 {
                    StreakXPPill()
                        .opacity(showStatus ? collapse : 1)
                    AvatarButton(size: 30)
                }
            }
        }
        .frame(height: isWide ? 34 : 44)
        .padding(.horizontal, Metrics.margin)
        .padding(.top, isWide ? 0 : 4)
        .background(Palette.paper.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Hairline().opacity(collapse) }
    }
}
