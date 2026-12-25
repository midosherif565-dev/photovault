import SwiftUI

/// Three cards, once, on the first run. Nothing here repeats on a later launch:
/// the flag is written when it is finished or skipped, because a tour that comes
/// back is a nag.
struct TourView: View {
    var onFinish: () -> Void
    var onManual: () -> Void = {}
    @State private var showManual = false

    @State private var page = 0

    private struct Card {
        let symbol: String
        let title: String
        let body: String
    }

    private let cards: [Card] = [
        Card(symbol: "lock.shield",
             title: "كل صورة بتتقفل لوحدها",
             body: "الصور بتتشفر على الجهاز بمفتاح مش بيسيبه. مفيش حساب ولا نسخ سحابي، ومحدش بيقدر يفتحها غيرك."),
        Card(symbol: "lock.doc",
             title: "الملف اللي بيفضل",
             body: "من الإعدادات تقدر تطلع أرشيف مشفّر واحد. ده الشيء الوحيد اللي بيعيش بعد ما التطبيق يتشال أو الموبايل يتغير."),
        Card(symbol: "hand.draw",
             title: "لمسة واحدة تفرق",
             body: "في الصور: دبل تاب يزوّم. في الفيديو: دبل تاب شمال أو يمين بيرجع أو بيقدّم ١٠ ثواني. اسحب على الشاشة وأنت بتختار.")
    ]

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Spacer(minLength: 0)
            TabView(selection: $page) {
                ForEach(Array(cards.enumerated()), id: \.offset) { pair in
                    VStack(spacing: Theme.Space.m) {
                        Image(systemName: pair.element.symbol)
                            .font(.system(size: 42, weight: .light))
                            .foregroundStyle(Theme.accent)
                            .padding(.bottom, Theme.Space.xs)
                        Text(pair.element.title)
                            .font(Theme.Text.title)
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.center)
                        Text(pair.element.body)
                            .font(Theme.Text.callout)
                            .foregroundStyle(Theme.inkSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                            .padding(.horizontal, Theme.Space.l)
                    }
                    .tag(pair.offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            Spacer(minLength: 0)

            if page == cards.count - 1 {
                Button(T.manual) {
                    Theme.Haptics.tap()
                    showManual = true
                }
                .font(Theme.Text.label)
                .foregroundStyle(Theme.accent)
                .padding(.vertical, Theme.Space.xs)
                .frame(minHeight: 44)
            }

            HStack(spacing: Theme.Space.s) {
                Button(T.tourSkip) {
                    Theme.Haptics.tap()
                    onFinish()
                }
                .font(Theme.Text.label)
                .foregroundStyle(Theme.inkSecondary)
                .frame(maxWidth: .infinity, minHeight: 48)

                PrimaryButton(title: page == cards.count - 1 ? T.tourDone : T.tourNext,
                              symbol: page == cards.count - 1 ? "checkmark" : "chevron.left") {
                    if page == cards.count - 1 {
                        onFinish()
                    } else {
                        withAnimation(Theme.Motion.snappy) { page += 1 }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.bottom, Theme.Space.l)
        }
        .background(VaultBackground())
        // Inside the tour, not behind it: a sheet from the root while the tour
        // covers the screen never appeared.
        .sheet(isPresented: $showManual) {
            ManualView()
        }
    }
}
