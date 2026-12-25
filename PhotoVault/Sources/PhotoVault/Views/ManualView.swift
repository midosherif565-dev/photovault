import SwiftUI

/// The manual, in the app, in his language. One chapter per page, turned like a
/// book: the page you are on sits flat, the ones either side are slightly
/// smaller and dimmer, so the swipe reads as a page turning rather than a tab
/// changing.
struct ManualView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    struct Chapter: Identifiable {
        let id: Int
        let symbol: String
        let title: String
        let body: [String]
    }

    private let chapters: [Chapter] = [
        Chapter(id: 0, symbol: "square.and.arrow.down", title: "الاستيراد", body: [
            "من Photos: زرار + في المكتبة، اختار الصور أو الفيديوهات، وهي بتتقفل وتتحفظ.",
            "من Files أو أي تطبيق تاني: اسحب الملف وارميه على الشبكة، أو افتحه بـ «Photo Vault» من قائمة المشاركة.",
            "كل ملف بيتحقق بعد ما يتكتب: التطبيق بيفك تشفيره ويقارن الهاش قبل ما يقول إنه اتحفظ.",
            "«امسح الأصل» مش بيشتغل غير بعد التحقق، ومش بيشتغل خالص مع الـ Live Photos."
        ]),
        Chapter(id: 1, symbol: "photo", title: "العارض", body: [
            "اضغط على أي صورة تفتحها بالحجم الكامل. اسحب يمين أو شمال تتنقل.",
            "دبل تاب يزوّم على النقطة اللي لمستها، ودبل تاب تاني يرجّع.",
            "اسحب لتحت تقفل الصورة وترجع للشبكة.",
            "اختيار متعدد: اضغط «اختار»، وبعدين اسحب صباعك على الشبكة وهو بيختار كل خلية بيعدي عليها."
        ]),
        Chapter(id: 2, symbol: "video", title: "الفيديو", body: [
            "ضغطة تشغّل أو توقف. دبل تاب على يمين الشاشة يقدّم ١٠ ثواني، وعلى الشمال يرجّع ١٠ ثواني، ومعاها بادج واهتزاز.",
            "اسحب على الشريط تحت: فقاعة فوق صباعك بتوريك الفريم اللي هتوقف عليه، والسيك بيحصل مرة واحدة عند الرفع.",
            "الفيلم بيرجع من المكان اللي سيبته، ولو خلص بيظهر زرار إعادة (التكرار التلقائي مقفول).",
            "الفيلم بيتشغّل من الخزنة مباشرة، من غير ما يتفكّ كله لملف مؤقت."
        ]),
        Chapter(id: 3, symbol: "rectangle.stack", title: "الألبومات", body: [
            "الصور والفيديو والمفضلة والمحذوفة أخيراً، كلها ألبومات بتتحدّث لوحدها.",
            "من البحث: دوّر، وبعدين اضغط أيقونة العلامة تحفظ البحث كألبوم. الألبوم ده بيفضل يطابق الجديد، مش صورة مجمّدة.",
            "تحذف ألبوم محفوظ من قائمة الضغط المطوّل عليه."
        ]),
        Chapter(id: 4, symbol: "lock.doc", title: "الأرشيف المشفّر", body: [
            "الإعدادات ← تصدير أرشيف مشفّر: بتختار كلمة سر، والتطبيق بيطلع ملف واحد بامتداد .pvault.",
            "الملف ده هو النسخة اللي بتفضل بعد ما التطبيق يتشال أو الموبايل يتغير أو الـ Apple ID يتغير. مفتاح الخزنة بيموت مع التطبيق، والأرشيف هو الباكب.",
            "كلمة السر مش محفوظة في أي مكان، ولو ضاعت الملف مش هيتفتح.",
            "الاسترجاع: على جهاز فاضي، الإعدادات ← استيراد أرشيف مشفّر، اختار الملف واكتب كلمة السر. لو فيه أي بايت متغيّر، الاسترجاع بيترفض كله ومفيش حاجة بتتكتب."
        ]),
        Chapter(id: 5, symbol: "key.horizontal", title: "كود الاستعادة", body: [
            "أول ما تعمل خزنة، بيظهر كود من ٢٤ حرف مرة واحدة بس. اكتبه على ورق، مش على الموبايل.",
            "لو نسيت الباسكود: شاشة القفل ← «نسيت الباسكود؟» ← الكود ← باسكود جديد. صورك بتفضل زي ما هي، لأن المفتاح ما بيتغيرش.",
            "الكود بيتقبل بأي شكل: بشرطات، مسافات، أو حروف صغيرة."
        ]),
        Chapter(id: 6, symbol: "shield.lefthalf.filled", title: "اللي التطبيق ما بيحميكش منه", body: [
            "اللي يعرف الباسكود بيفتح الخزنة. مفيش حساب ومفيش استرجاع من بعيد، وده بالتصميم.",
            "أي حاجة بتطلع من الخزنة — صورة شاركتها، أو سكرين شوت — بتبقى برّه الحماية.",
            "iOS مبيسمحش لأي تطبيق يمنع تصوير الشاشة. التطبيق بيغطّي نفسه لما الشاشة بتتسجل أو بتتعرض على شاشة تانية، بس ده حد النظام.",
            "لو مسحت التطبيق، الصور بتروح معاه. الأرشيف هو النسخة الوحيدة اللي بتفضل."
        ]),
        Chapter(id: 7, symbol: "chart.pie", title: "المساحة والتكرار", body: [
            "الإعدادات ← المساحة: إجمالي على الديسك، حجم الأصل، وتكلفة التشفير، بالنوع وبالشهر وأكبر العناصر. الأرقام من الملفات نفسها.",
            "الإعدادات ← صور مكررة: بيقارن الهاش بعد فك التشفير. مفيش مسح تلقائي — بيتنقل للسلة بعد ما توافق، ويرجع منه خلال ٣٠ يوم."
        ])
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(T.manualTitle)
                    .font(Theme.Text.title)
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button(T.done) { dismiss() }
                    .font(Theme.Text.label)
                    .foregroundStyle(Theme.accent)
                    .padding(.vertical, Theme.Space.xs)
                    .frame(minHeight: 44)
            }
            .padding(Theme.Space.m)

            TabView(selection: $page) {
                ForEach(chapters) { chapter in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.Space.m) {
                            HStack(spacing: Theme.Space.s) {
                                Image(systemName: chapter.symbol)
                                    .font(.system(size: 18, weight: .light))
                                    .foregroundStyle(Theme.accent)
                                Text(chapter.title)
                                    .font(Theme.Text.headline)
                                    .foregroundStyle(Theme.ink)
                            }
                            ForEach(Array(chapter.body.enumerated()), id: \.offset) { line in
                                Text(line.element)
                                    .font(Theme.Text.callout)
                                    .foregroundStyle(Theme.inkSecondary)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.l)
                        .background(VaultCardBackground())
                        .padding(.horizontal, Theme.Space.m)
                        .scaleEffect(page == chapter.id ? 1 : 0.94)
                        .opacity(page == chapter.id ? 1 : 0.55)
                        .animation(Theme.Motion.snappy, value: page)
                    }
                    .tag(chapter.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .interactive))
        }
        .background(VaultBackground())
    }
}
