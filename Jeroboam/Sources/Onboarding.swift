import SwiftUI
import PhotosUI

struct OnboardingView: View {
    @Environment(GameProgress.self) private var progress
    @State private var step = 0
    @State private var level = 1
    @State private var goal = 20
    @State private var appear = false
    @State private var quiz = false
    @State private var account = Account.shared
    // welcome back (steps 10, 11, 12)
    @AppStorage("jero.avatarVersion") private var avatarVersion = 0
    @AppStorage("jero.name") private var storedName = ""
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var crop: CropItem? = nil
    @State private var placed: Int? = nil
    @State private var levelBefore = 1
    // about you (steps 1–3), each can be skipped
    @AppStorage("jero.experience") private var experience = ""
    @AppStorage("jero.country") private var country = ""
    @State private var nameDraft = ""
    @State private var countryDraft = OnboardingView.phoneCountry
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack {
            Palette.paper.ignoresSafeArea()
            VStack(spacing: 0) {
                if step > 0 && step < 10 {
                    HStack(spacing: 6) {
                        ForEach(1..<7) { i in
                            Capsule().fill(i <= step ? Palette.wine : Palette.line).frame(height: 3)
                        }
                    }
                    .padding(.horizontal, Metrics.margin)
                    .padding(.top, 12)
                }
                Group {
                    switch step {
                    case 0: welcome
                    case 1: nameStep
                    case 2: experienceStep
                    case 3: countryStep
                    case 4: levelStep
                    case 5: goalStep
                    case 6: reminderStep
                    case 10: welcomeBack
                    case 11: pickUp
                    default: quizResult
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                .id(step)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: step)
        .onAppear { Usage.onboarding(step) }
        .onChange(of: step) { _, s in Usage.onboarding(s) }   // where new people stop (owner's page)
        .fullScreenCover(isPresented: $quiz) {
            PlacementQuizView { result in
                if step >= 10 {
                    // coming back: the quiz can only open more levels, never take any away
                    if let result { levelBefore = currentLevel; placed = result; unlock(upTo: result); step = 12 }
                } else if let result { level = result; step = 5 }
                quiz = false
            }
        }
        // iCloud found this player's progress: go to the welcome back, from the first page after a short pause, or from the
        // middle of the new-player pages straight away
        .onChange(of: account.returning, initial: true) { _, back in
            guard back, step < 10 else { return }
            if step == 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if step == 0 && account.returning { step = 10 } }
            } else {
                step = 10
            }
        }
        .fullScreenCover(item: $crop) { c in
            SquareCropView(image: c.image) { square in
                UserProfile.savePhoto(square)
                avatarVersion += 1
                CloudSync.shared.profileChanged()
                Haptics.success()
            }
        }
        .onChange(of: photoItem) { _, it in
            guard let it else { return }
            Task {
                if let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    crop = CropItem(image: img)
                }
                photoItem = nil
            }
        }
    }

    // MARK: Welcome back

    private var displayName: String {
        let n = storedName.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? progress.data.name.trimmingCharacters(in: .whitespaces) : n
    }
    private var currentLevel: Int { max(progress.data.startLevel, progress.data.unlockedLevels.max() ?? 1) }

    private var welcomeBack: some View {
        VStack(spacing: 0) {
            Spacer()
            Avatar(size: 128, version: avatarVersion, name: displayName)
                .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 4))
                .shadow(color: Palette.wine.opacity(0.18), radius: 18, y: 8)
            Text(displayName.isEmpty ? "Welcome back" : "Welcome back, \(displayName)")
                .font(.jero(size: 30, weight: .bold)).foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center).padding(.top, 28)
            Text("Your progress, cellar and tastings came back with your iCloud account.")
                .font(.jero(size: 15.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.top, 8)
            HStack(spacing: 10) {
                stat("\(currentLevel)", "Level")
                stat("\(progress.data.xp)", "XP")
                stat("\(progress.data.lessons.count)", progress.data.lessons.count == 1 ? "Lesson" : "Lessons")
            }
            .padding(.top, 26)
            Spacer()
            VStack(spacing: 10) {
                Button("Continue") { Haptics.tap(); step = 11 }
                    .buttonStyle(PrimaryButtonStyle())
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label(UserProfile.photo() == nil ? "Add a picture" : "Change picture", systemImage: "camera")
                        .font(.jero(size: 15, weight: .semibold)).foregroundStyle(Palette.wine)
                        .frame(maxWidth: .infinity).frame(height: 46)
                }
                .id(avatarVersion)
            }
            .padding(.bottom, 16)
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.numeric(20, .semibold)).foregroundStyle(Palette.ink)
            Text(label).font(.jero(size: 12)).foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }

    private var pickUp: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("How would you like to pick up?").font(.jero(size: 28, weight: .bold)).foregroundStyle(Palette.ink)
                Text("Carry on where you were, or see whether your level has gone up since.")
                    .font(.jero(size: 15)).foregroundStyle(Palette.inkSoft)
            }
            .padding(.top, 36)
            VStack(spacing: 12) {
                choice("arrow.forward.circle", "Carry on where I left off",
                       "Level \(currentLevel), with everything you have done so far.") { finishReturning() }
                choice("sparkles", "Test my knowledge again",
                       "10 quick questions. If you have moved up, the next level opens; nothing you have is taken away.") { quiz = true }
            }
            .padding(.top, 28)
            Spacer()
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func choice(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(Palette.wine).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(detail).font(.jero(size: 14)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.inkFaint).padding(.top, 4)
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }

    private var quizResult: some View {
        let p = placed ?? levelBefore
        let up = p > levelBefore
        return VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle().fill(Palette.wineSoft).frame(width: 130, height: 130)
                Image(systemName: up ? "arrow.up.circle" : "checkmark.circle").font(.system(size: 50, weight: .light)).foregroundStyle(Palette.wine)
            }
            Text(up ? "You have moved up" : "Right where you are")
                .font(.jero(size: 30, weight: .bold)).foregroundStyle(Palette.ink).padding(.top, 30)
            Text(up ? "The quiz placed you at Level \(p). It is open now, next to everything you had."
                    : "The quiz placed you at Level \(p). You are on Level \(levelBefore), so nothing changes: carry on from there.")
                .font(.jero(size: 15.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
                .padding(.horizontal, 20).padding(.top, 10)
            Spacer()
            Button("Continue") { finishReturning() }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, 16)
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func unlock(upTo n: Int) {
        guard n > currentLevel else { return }
        var d = progress.data
        for k in 1...n where !d.unlockedLevels.contains(k) { d.unlockedLevels.append(k) }
        d.startLevel = max(d.startLevel, n)
        progress.data = d
    }

    private func finishReturning() {
        Haptics.success()
        account.returning = false
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer()
            BrandDroplet(size: 104)
                .scaleEffect(appear ? 1 : 0.85)
                .opacity(appear ? 1 : 0)
                .padding(.bottom, 36)
            Text("Jero").font(.system(size: 52, weight: .bold)).kerning(-0.8).foregroundStyle(Palette.ink)
            Text("Learn wine. Taste better.")
                .font(.system(size: 16)).foregroundStyle(Palette.inkSoft).padding(.top, 2)
            VStack(alignment: .leading, spacing: 16) {
                bullet("graduationcap", "Three levels, from first sip to advanced study")
                bullet("map", "Illustrated maps of the world’s great regions")
                bullet("flame", "Short daily lessons that build a streak")
                bullet("camera", "A tasting journal that recognises your bottles")
            }
            .padding(.top, 44)
            .opacity(appear ? 1 : 0)
            Spacer()
            // sharing label photos is on by default and lives in Profile > About you (owner, 2 Dec)
            VStack(spacing: 10) {
                Button(account.returning ? "Continue" : "Get started") { step = account.returning ? 10 : 1 }
                    .buttonStyle(PrimaryButtonStyle())
                // a new phone looks for the player's progress in iCloud first (no sign-in: it follows the iCloud account);
                // when it is found, the app opens straight on the player's level
                if account.returning {
                    Text("We found your progress in iCloud.")
                        .font(.system(size: 13.5)).foregroundStyle(Palette.inkSoft)
                        .frame(height: 46)
                } else if account.restoring {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Looking for your progress in iCloud…")
                            .font(.system(size: 13.5)).foregroundStyle(Palette.inkSoft)
                    }
                    .frame(height: 46)
                } else {
                    Text("Your progress and journal follow your iCloud account.")
                        .font(.system(size: 12.5)).foregroundStyle(Palette.inkFaint)
                        .frame(height: 46)
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.bottom, 16)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.9)) { appear = true } }
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 16, weight: .light)).foregroundStyle(Palette.wine).frame(width: 24)
            Text(text).font(.jero(size: 15.5)).foregroundStyle(Palette.ink.opacity(0.85))
        }
    }

    // MARK: About you

    /// The phone's own country, offered first on "Where do you live?".
    static var phoneCountry: String {
        guard let r = Locale.current.region?.identifier else { return "" }
        return Locale.current.localizedString(forRegionCode: r) ?? ""
    }

    static let experiences: [(String, String, Int)] = [
        ("Just starting", "I enjoy a glass, I'd like to know more", 1),
        ("Enthusiast", "I read labels and have favorites", 2),
        ("Studying WSET 1", "Or the level 1 course of another school", 3),
        ("Studying WSET 2", "Grapes, regions and how wine is made", 4),
        ("Studying WSET 3", "The great regions in depth", 5),
        ("Trade professional", "I sell, buy or make wine", 5),
        ("Sommelier", "Wine is my job on the floor", 5),
    ]

    private func aboutHeader(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.serif(30)).foregroundStyle(Palette.ink)
            Text(detail).font(.jero(size: 15)).foregroundStyle(Palette.inkSoft)
        }
        .padding(.top, 30)
    }

    private func aboutButtons(canContinue: Bool, next: Int, save: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Button("Continue") { Haptics.tap(); save(); nameFocused = false; step = next }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canContinue).opacity(canContinue ? 1 : 0.45)
            Button("Skip for now") { nameFocused = false; step = next }
                .buttonStyle(SecondaryButtonStyle(color: Palette.inkSoft))
        }
        .padding(.top, 8).padding(.bottom, 16)
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            aboutHeader("What shall we call you?", "Your name appears on your profile and in your journal.")
            TextField("Your name", text: $nameDraft)
                .font(.jero(size: 20, weight: .semibold)).foregroundStyle(Palette.ink)
                .textContentType(.givenName).textInputAutocapitalization(.words).autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($nameFocused)
                .onSubmit { if !trimmedName.isEmpty { saveName(); step = 2 } }
                .padding(.horizontal, 18).frame(height: 58)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(nameFocused ? Palette.wine.opacity(0.6) : Palette.line, lineWidth: 1))
                .padding(.top, 30)
            Spacer()
            aboutButtons(canContinue: !trimmedName.isEmpty, next: 2) { saveName() }
        }
        .padding(.horizontal, Metrics.margin)
        .onAppear {
            if nameDraft.isEmpty { nameDraft = storedName }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if step == 1 { nameFocused = true } }
        }
    }

    private var trimmedName: String { nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func saveName() {
        storedName = trimmedName
        progress.data.name = trimmedName
        CloudSync.shared.profileChanged()
    }

    private var experienceStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    aboutHeader(storedName.isEmpty ? "Where are you with wine?" : "Where are you with wine, \(storedName)?",
                                "Studying for an exam? Tell us and we'll suggest where to start.")
                    VStack(spacing: 8) {
                        ForEach(Self.experiences, id: \.0) { e in experienceOption(e.0, e.1, e.2) }
                    }
                    .padding(.top, 24)
                }
            }
            .scrollIndicators(.hidden)
            aboutButtons(canContinue: !experience.isEmpty, next: 3) { }
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func experienceOption(_ title: String, _ detail: String, _ suggested: Int) -> some View {
        let on = experience == title
        return Button {
            Haptics.tap()
            experience = title
            level = suggested   // the level page opens on the level that suits it
            CloudSync.shared.profileChanged()
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.jero(size: 16.5, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(detail).font(.jero(size: 13.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(on ? Palette.wine : Palette.inkFaint)
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? Palette.wineSoft : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(on ? Palette.wine.opacity(0.6) : Palette.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var countryStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            aboutHeader("Where do you live?", "We'll show prices in your currency and point out wines from near you.")
            Menu {
                Picker("Country", selection: $countryDraft) {
                    ForEach(AboutYouSection.countries(including: countryDraft), id: \.self) {
                        Text($0.isEmpty ? "Not set" : $0).tag($0)
                    }
                }
            } label: {
                HStack(spacing: 14) {
                    Text(countryDraft.isEmpty ? "🌍" : Flag.emoji(for: countryDraft)).font(.system(size: 28))
                    Text(countryDraft.isEmpty ? "Choose your country" : countryDraft)
                        .font(.jero(size: 18, weight: .semibold))
                        .foregroundStyle(countryDraft.isEmpty ? Palette.inkSoft : Palette.ink)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.inkSoft)
                }
                .padding(.horizontal, 18).frame(height: 64)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            }
            .padding(.top, 30)
            Spacer()
            aboutButtons(canContinue: !countryDraft.isEmpty, next: 4) {
                country = countryDraft
                if let code = Currency.forCountry(named: countryDraft), Currency.choices.contains(code) { Currency.code = code }
                CloudSync.shared.profileChanged()
            }
        }
        .padding(.horizontal, Metrics.margin)
        .onAppear { if !country.isEmpty { countryDraft = country } }
    }

    private var levelStep: some View {
        VStack(alignment: .leading, spacing: 0) {
          ScrollView {
           VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Find your level").font(.serif(30)).foregroundStyle(Palette.ink)
                Text("Take the quiz and we'll place you, or pick a level yourself below.").font(.jero(size: 15)).foregroundStyle(Palette.inkSoft)
            }
            .padding(.top, 30)
            // the quiz comes first: a big, inviting card at the top
            Button { Haptics.tap(); quiz = true } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "wineglass.fill").font(.system(size: 96)).foregroundStyle(.white.opacity(0.13)).rotationEffect(.degrees(14)).offset(x: 14, y: -6)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                            Text("TAKE A QUIZ TO KNOW YOUR LEVEL").font(.jero(size: 11.5, weight: .bold)).kerning(0.8)
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        Text("Think you know wine?").font(.jero(size: 22, weight: .bold)).foregroundStyle(.white)
                        Text("10 quick questions, 3 minutes, a fun fact with every answer. Most people are surprised.")
                            .font(.system(size: 14)).foregroundStyle(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Text("Start the quiz").font(.jero(size: 14.5, weight: .semibold))
                            Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(Palette.wine).padding(.horizontal, 16).frame(height: 38)
                        .background(Capsule().fill(.white)).padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.wine, Palette.wine.mix(with: .black, 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Palette.wine.opacity(0.25), radius: 14, y: 6)
            }
            .buttonStyle(PressableStyle())
            .padding(.top, 20)
            Text("OR CHOOSE YOURSELF").font(.jero(size: 11.5, weight: .bold)).kerning(1).foregroundStyle(Palette.inkFaint).padding(.top, 22)
            VStack(spacing: 10) {
                levelOption(1, "New to wine", "How wine is made, tasting and the great grapes.")
                levelOption(2, "I drink it, I'd like to understand it", "The wine world, food pairing, serving and scores.")
                levelOption(3, "I know a little", "Vineyard, winery, labels and more grapes.")
                levelOption(4, "Keen and studying", "Sparkling, sweet, viticulture, winemaking, Bordeaux and Burgundy.")
                levelOption(5, "Ready for the great regions", "Every classic region in depth, from the Rhône to the New World.")
            }
            .padding(.top, 10)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "gift.fill").font(.system(size: 15)).foregroundStyle(Palette.wine)
                Text("**Level \(level) will be unlocked for you.** Whichever level you choose is yours to use.")
                    .font(.system(size: 14)).foregroundStyle(Palette.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.wineSoft))
            .padding(.top, 14)
           }
          }
          .scrollIndicators(.hidden)
            Button("Continue with Level \(level)") { step = 5 }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 8).padding(.bottom, 16)
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func levelOption(_ n: Int, _ title: String, _ detail: String) -> some View {
        Button {
            Haptics.tap()
            level = n
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Text("\(n)").font(.serif(26, .light)).foregroundStyle(Palette.level(n)).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(detail).font(.jero(size: 14)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: level == n ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(level == n ? Palette.wine : Palette.inkFaint)
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(level == n ? Palette.wineSoft : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(level == n ? Palette.wine.opacity(0.6) : Palette.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var goalStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pick a daily goal").font(.serif(30)).foregroundStyle(Palette.ink)
                Text("A lesson takes about five minutes and earns 10–20 XP.").font(.jero(size: 15)).foregroundStyle(Palette.inkSoft)
            }
            .padding(.top, 36)
            VStack(spacing: 0) {
                goalOption(10, "Casual", "About 5 minutes a day")
                Hairline()
                goalOption(20, "Regular", "About 10 minutes a day")
                Hairline()
                goalOption(30, "Serious", "About 15 minutes a day")
                Hairline()
                goalOption(50, "Intense", "About 25 minutes a day")
            }
            .cardStyle(padding: 4)
            .padding(.top, 30)
            Spacer()
            Button("Continue") { step = 6 }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.bottom, 16)
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func goalOption(_ xp: Int, _ title: String, _ detail: String) -> some View {
        Button {
            Haptics.tap()
            goal = xp
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(detail).font(.jero(size: 13.5)).foregroundStyle(Palette.inkSoft)
                }
                Spacer()
                Text("\(xp) XP").font(.numeric(15, .medium)).foregroundStyle(goal == xp ? Palette.wine : Palette.inkSoft)
                Image(systemName: goal == xp ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(goal == xp ? Palette.wine : Palette.inkFaint)
            }
            .padding(.horizontal, 16).padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var reminderStep: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle().fill(Palette.wineSoft).frame(width: 130, height: 130)
                Image(systemName: "bell").font(.system(size: 44, weight: .light)).foregroundStyle(Palette.wine)
            }
            Text("A gentle nudge?").font(.serif(30)).foregroundStyle(Palette.ink).padding(.top, 32)
            Text("A fun wine fact at lunchtime, and a quiet nudge to practice in the evening. You can change this in your profile.")
                .font(.system(size: 15.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
                .lineSpacing(3).padding(.horizontal, 20).padding(.top, 10)
            Spacer()
            VStack(spacing: 10) {
                Button("Turn on notifications") { finish(reminders: true) }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Not now") { finish(reminders: false) }
                    .buttonStyle(SecondaryButtonStyle(color: Palette.inkSoft))
            }
            .padding(.bottom, 16)
        }
        .padding(.horizontal, Metrics.margin)
    }

    private func finish(reminders: Bool) {
        var d = progress.data
        d.startLevel = level
        _ = Plus.freeLevel(startLevel: level)   // the free level is fixed here, once
        d.dailyGoal = goal
        for n in 1...level where !d.unlockedLevels.contains(n) { d.unlockedLevels.append(n) }
        d.onboarded = true
        progress.data = d
        Usage.count("ob:done")
        if reminders { progress.setReminders(true) }
        Haptics.success()
    }
}
