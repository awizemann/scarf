import Testing
@testable import ScarfCore

/// `ModelCatalogService.providerMatchesSearch` — the model picker's
/// provider filter (#158).
@Suite struct ProviderSearchTests {

    private func codex(_ query: String) -> Bool {
        ModelCatalogService.providerMatchesSearch(
            query, providerID: "openai-codex", providerName: "ChatGPT or Codex Subscription")
    }

    @Test func codexIsFoundByEveryNaturalSpelling() {
        #expect(codex("openai codex"))
        #expect(codex("codex"))
        #expect(codex("chatgpt"))
        #expect(codex("OpenAI Codex Subscription"))
        #expect(codex("  Codex  "))
    }

    @Test func everyWordMustMatch() {
        #expect(!codex("openai gemini"))
        #expect(!ModelCatalogService.providerMatchesSearch(
            "openai codex", providerID: "openai", providerName: "OpenAI"))
    }

    @Test func aliasSpellingsFindTheCanonicalProvider() {
        #expect(ModelCatalogService.providerMatchesSearch(
            "claude", providerID: "anthropic", providerName: "Anthropic"))
        #expect(ModelCatalogService.providerMatchesSearch(
            "grok", providerID: "xai", providerName: "xAI"))
    }

    @Test func emptyQueryMatchesEverything() {
        #expect(codex(""))
        #expect(codex("   "))
    }
}
