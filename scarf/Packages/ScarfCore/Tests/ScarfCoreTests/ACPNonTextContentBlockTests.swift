import Testing
import Foundation
@testable import ScarfCore

/// gh#153 step 6: Hermes v1.1.0 never sends image / resource / resource_link
/// blocks to the client — every outbound chunk is a text block
/// (`update_agent_message_text`, history `TextContentBlock`,
/// `tool_content(text_block(...))`, plus `tool_diff_content`). ACP allows
/// them, though, so these lock in that such blocks are ignored and never
/// break chat parsing or change the text of a mixed message.
@Suite struct ACPNonTextContentBlockTests {

    private func parse(_ update: String) -> ACPEvent? {
        let json = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":"# + update + "}}"
        guard let raw = try? JSONDecoder().decode(ACPRawMessage.self, from: Data(json.utf8)) else {
            Issue.record("fixture didn't decode")
            return nil
        }
        return ACPEventParser.parse(notification: raw)
    }

    private static let blocks: [String] = [
        #"{"type":"image","data":"iVBORw0KGgo=","mimeType":"image/png"}"#,
        #"{"type":"image","data":12,"mimeType":null}"#,  // malformed
        #"{"type":"image","data":""# + String(repeating: "A", count: 200_000) + #"","mimeType":"image/png"}"#,  // oversized
        #"{"type":"resource_link","uri":"file:///etc/passwd","name":"x","mimeType":"image/png"}"#,
        #"{"type":"resource","resource":{"uri":"file:///a.png","blob":"AAAA","mimeType":"image/png"}}"#,
        #"{"type":"resource","resource":{"uri":"file:///a.txt","text":"secret embedded text"}}"#,
        #"{"type":"audio","data":"AAAA","mimeType":"audio/wav"}"#,
        #"{"type":"something_new","whatever":[1,2,3]}"#,
        #"[]"#,
        #"null"#,
    ]

    @Test(arguments: blocks)
    func agentChunkWithNonTextBlockParsesAsEmptyText(block: String) {
        guard case let .messageChunk(sid, text, _, _, messageId) =
                parse(#"{"sessionUpdate":"agent_message_chunk","messageId":"m1","content":"# + block + "}") else {
            Issue.record("expected .messageChunk"); return
        }
        #expect(sid == "s1")
        #expect(text == "")
        #expect(messageId == "m1")
    }

    @Test(arguments: blocks)
    func thoughtAndUserChunksIgnoreNonTextBlocks(block: String) {
        guard case let .thoughtChunk(_, text, _) =
                parse(#"{"sessionUpdate":"agent_thought_chunk","content":"# + block + "}") else {
            Issue.record("expected .thoughtChunk"); return
        }
        #expect(text == "")
        guard case let .userMessageChunk(_, utext, _, _) =
                parse(#"{"sessionUpdate":"user_message_chunk","content":"# + block + "}") else {
            Issue.record("expected .userMessageChunk"); return
        }
        #expect(utext == "")
    }

    @Test func toolCallContentKeepsTextAndDropsNonTextBlocks() {
        let items = Self.blocks.map { #"{"type":"content","content":"# + $0 + "}" }
            + [#"{"type":"content","content":{"type":"text","text":"done"}}"#]
        let update = #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"x","kind":"read","status":"pending","content":["#
            + items.joined(separator: ",") + "]}"
        guard case let .toolCallStart(_, call) = parse(update) else {
            Issue.record("expected .toolCallStart"); return
        }
        #expect(call.content == "done")

        let upd = #"{"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"completed","content":["#
            + items.joined(separator: ",") + "]}"
        guard case let .toolCallUpdate(_, event) = parse(upd) else {
            Issue.record("expected .toolCallUpdate"); return
        }
        #expect(event.content == "done")
    }

    @Test func textChunkIsUnchangedByThisSuitesFixtures() {
        guard case let .messageChunk(_, text, _, _, _) =
                parse(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hi ![a](https://x.test/a.png)"}}"#) else {
            Issue.record("expected .messageChunk"); return
        }
        #expect(text == "hi ![a](https://x.test/a.png)")
    }
}
