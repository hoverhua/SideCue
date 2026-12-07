import Speech
import SwiftUI

enum TranscriptionLanguages {
    static let defaults = ["zh-CN", "en-US"]

    static func usesBundledMandarin(_ locale: Locale) -> Bool {
        ["zh", "zh-CN", "zh-Hans", "zh-Hans-CN"].contains(locale.identifier(.bcp47))
    }

    static func supported() async -> [String] {
        var locales = Set<Locale>()
        if #available(macOS 26, iOS 26, *), SpeechTranscriber.isAvailable {
            locales.formUnion(await SpeechTranscriber.supportedLocales)
        }
        for locale in SFSpeechRecognizer.supportedLocales() {
            guard !Task.isCancelled else { break }
            if SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true {
                locales.insert(locale)
            }
        }
        return choices(for: locales)
    }

    static func choices(for locales: Set<Locale>) -> [String] {
        let identifiers = Set(locales.map { usesBundledMandarin($0) ? "zh-CN" : $0.identifier(.bcp47) })
        return defaults + identifiers.subtracting(defaults).sorted {
            let order = name($0).localizedStandardCompare(name($1))
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    static func name(_ identifier: String) -> String {
        switch identifier {
        case "zh-CN":
            #if os(iOS)
            return "普通话与英语混说 · 本机"
            #else
            return "普通话"
            #endif
        case "en-US": return "English"
        default: return Locale(identifier: "zh-Hans").localizedString(forIdentifier: identifier) ?? identifier
        }
    }
}

struct TranscriptionLanguagePicker: View {
    @Binding var selection: String
    @State private var supported = TranscriptionLanguages.defaults

    var body: some View {
        Picker("转写语言", selection: $selection) {
            ForEach(supported.contains(selection) ? supported : supported + [selection], id: \.self) { identifier in
                Text(TranscriptionLanguages.name(identifier)).tag(identifier)
            }
        }
        .accessibilityIdentifier("settings.transcriptionLanguage")
        .task {
            let choices = await TranscriptionLanguages.supported()
            if !Task.isCancelled { supported = choices }
        }
    }
}
