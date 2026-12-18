import Testing
@testable import LanguagePicker

struct LanguagePickerTests {
    @Test func labelsUseFlagAndUppercaseCodeForTrigger() {
        let option = LanguagePicker.Option(code: "ru", flagEmoji: "🇷🇺", endonym: "Русский")

        #expect(option.id == "ru")
        #expect(option.triggerLabel == "🇷🇺 RU")
        #expect(option.rowLabel == "🇷🇺 Русский")
    }

    @Test func labelsPreserveProvidedEndonymAndAlreadyUppercaseCode() {
        let option = LanguagePicker.Option(code: "EN", flagEmoji: "🇬🇧", endonym: "English")

        #expect(option.triggerLabel == "🇬🇧 EN")
        #expect(option.rowLabel == "🇬🇧 English")
    }
}
