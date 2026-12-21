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

    /// Hermes routes bare `openai` through OpenRouter; that is not a name.
    @Test func openAIDoesNotFindOpenRouter() {
        func openRouter(_ query: String) -> Bool {
            ModelCatalogService.providerMatchesSearch(
                query, providerID: "openrouter", providerName: "OpenRouter")
        }
        #expect(!openRouter("openai"))
        #expect(openRouter("openrouter"))
        #expect(openRouter("open"))
        #expect(ModelCatalogService.providerMatchesSearch(
            "openai", providerID: "openai-api", providerName: "OpenAI"))
    }

    @Test func emptyQueryMatchesEverything() {
        #expect(codex(""))
        #expect(codex("   "))
    }
}
