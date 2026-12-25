import CryptoKit
import Foundation
import Testing

@testable import Tinycast

extension T3CodeSuite {
    struct Addresses {
        @Test(arguments: [
            ("https://t3.example.test", "https://t3.example.test"),
            ("t3.example.test:8443/some/page?x=1#y", "https://t3.example.test:8443"),
            ("  HTTPS://T3.Example.test/  ", "https://t3.example.test"),
            ("http://127.0.0.1:3773", "http://127.0.0.1:3773"),
            ("http://localhost:3773/pair", "http://localhost:3773")
        ])
        func anAddressIsReducedToItsOrigin(_ typed: String, _ origin: String) {
            #expect(T3ServerAddress(typed)?.text == origin)
        }

        @Test(arguments: ["", "   ", "http://t3.example.test", "ftp://t3.example.test", "https://"])
        func plainHTTPAndNonsenseAreRefused(_ typed: String) {
            #expect(T3ServerAddress(typed) == nil)
        }

        @Test func theSocketFollowsTheAddress() throws {
            let address = try #require(T3ServerAddress("https://t3.example.test:8443"))
            #expect(address.socket.absoluteString == "wss://t3.example.test:8443/ws?orchestrationProtocol=2")
            let local = try #require(T3ServerAddress("http://127.0.0.1:3773"))
            #expect(local.socket.scheme == "ws")
        }

        @Test func aPairingLinkCarriesBothAddressAndCode() throws {
            let link = try #require(T3PairingInput(" https://t3.example.test/pair#token=AB%2BCD "))
            #expect(link.address?.text == "https://t3.example.test")
            #expect(link.code == "AB+CD")
            let hosted = try #require(
                T3PairingInput(
                    "https://pair.example.test/pair?host=https%3A%2F%2Ft3.example.test%3A8443#token=ABCD"))
            #expect(hosted.address?.text == "https://t3.example.test:8443")
        }

        @Test func aBareCodeCarriesNoAddress() {
            #expect(T3PairingInput("ABCD-1234")?.code == "ABCD-1234")
            #expect(T3PairingInput("ABCD-1234")?.address == nil)
            #expect(T3PairingInput("https://t3.example.test/pair") == nil)
            #expect(T3PairingInput("two words") == nil)
            #expect(T3PairingInput("") == nil)
        }
    }

    struct Proofs {
        private func part(_ proof: String, _ index: Int) throws -> Data {
            var text = String(proof.split(separator: ".")[index])
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while text.count % 4 != 0 { text += "=" }
            return try #require(Data(base64Encoded: text))
        }

        @Test func aProofIsSignedAndNamesTheRequest() throws {
            let key = P256.Signing.PrivateKey()
            let url = try #require(URL(string: "wss://t3.example.test/ws?orchestrationProtocol=2"))
            let proof = try T3Proof.make(
                method: "GET", url: url, token: "secret", key: key, now: Date(timeIntervalSince1970: 1_000))
            let claims = try #require(
                try JSONSerialization.jsonObject(with: part(proof, 1)) as? [String: Any])
            #expect(claims["htu"] as? String == "https://t3.example.test/ws")
            #expect(claims["htm"] as? String == "GET")
            #expect(claims["iat"] as? Int == 1_000)
            // SHA-256 of "secret", base64url without padding.
            #expect(claims["ath"] as? String == "K7gNU3sdo-OL0wNhqoVWhr3g6s1xYv72ol_pe_Unols")
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: part(proof, 2))
            let signed = proof.split(separator: ".").prefix(2).joined(separator: ".")
            #expect(key.publicKey.isValidSignature(signature, for: Data(signed.utf8)))
        }
    }

    struct Frames {
        @Test func exitsAreToldApart() throws {
            func exit(_ json: String) throws -> T3Exit? {
                guard
                    case .exit(_, let exit)? = try T3Frame.decode(
                        #"{"_tag":"Exit","requestId":"2","exit":\#(json)}"#
                    ).first
                else { return nil }
                return exit
            }
            #expect(try exit(#"{"_tag":"Success","value":{"sequence":4}}"#) == .success)
            #expect(
                try exit(#"{"_tag":"Failure","cause":[{"_tag":"Fail","error":{"message":"No"}}]}"#)
                    == .refused("No"))
            #expect(try exit(#"{"_tag":"Failure","cause":[{"_tag":"Die","defect":"boom"}]}"#) == .lost)
        }

        @Test func unknownFramesOnlyProveLife() throws {
            guard case .alive? = try T3Frame.decode(#"{"_tag":"Pong"}"#).first else {
                Issue.record("A heartbeat was read as something else")
                return
            }
            guard case .fatal? = try T3Frame.decode(#"{"_tag":"Defect","defect":"x"}"#).first else {
                Issue.record("A defect was not read as the end")
                return
            }
        }

        @Test func aSentMessageCarriesItsOwnIDs() throws {
            let message = T3OutgoingMessage(
                text: "Hello", threadID: T3Sample.thread, createdAt: .distantPast, makeID: { "ONE" })
            let text = try T3ClientFrame.dispatch(id: "7", .send(message, threadID: T3Sample.thread)).text
            let sent = try JSONDecoder().decode(FakeT3Socket.Sent.self, from: Data(text.utf8))
            #expect(sent.id == "7")
            #expect(sent.tag == "orchestration.dispatchCommand")
            #expect(sent.payload?.type == "message.dispatch")
            #expect(sent.payload?.commandId == "cmd:tinycast:one")
            #expect(sent.payload?.messageId == "msg:tinycast:one")
        }

        @Test func answersKeepTheirShape() throws {
            let text = try T3ClientFrame.dispatch(
                id: "1",
                .answer(
                    commandID: "c", threadID: "t", requestID: "r",
                    ["one": .one("Blue"), "many": .several(["Blue", "Green"])])
            ).text
            let frame = try #require(
                try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let answers = (frame["payload"] as? [String: Any])?["answers"] as? [String: Any]
            #expect(answers?["one"] as? String == "Blue")
            #expect(answers?["many"] as? [String] == ["Blue", "Green"])
        }
    }

    struct ThreadState {
        @Test func textGrowsWhereItBelongs() throws {
            var state = try T3Sample.state(
                T3Sample.snapshot(messages: [T3Sample.message("a", "Hé 👋", streaming: true)]))
            let good = try T3Sample.items(T3Sample.delta(11, "a", offset: 5, " there"))
            guard case .change(let sequence, let change)? = good.first else { return }
            let outcome = state.apply(change, sequence: sequence)
            #expect(outcome == .applied)
            #expect(state.messages.first?.text == "Hé 👋 there")
            // Sent again after a reconnect: counted once.
            let repeated = state.apply(change, sequence: sequence)
            #expect(repeated == .duplicate)
            #expect(state.messages.first?.text == "Hé 👋 there")
            guard
                case .change(_, let gap)? = try T3Sample.items(T3Sample.delta(12, "a", offset: 90, "x")).first
            else { return }
            let gapped = state.apply(gap, sequence: 12)
            #expect(gapped == .outOfStep)
        }

        @Test func anUnreadableEntryHidesNothingElse() throws {
            let state = try T3Sample.state(
                T3Sample.snapshot(
                    messages: [T3Sample.message("a", "One"), #"{"id":"broken"}"#],
                    items: [#"{"id":"x","type":"something_new"}"#]))
            #expect(state.messages.map(\.id) == ["a"])
            #expect(state.items.isEmpty)
        }

        @Test func messagesAreOrderedByTime() throws {
            let state = try T3Sample.state(
                T3Sample.snapshot(messages: [
                    T3Sample.message("late", "2", at: 5), T3Sample.message("early", "1", at: 1)
                ]),
                T3Sample.event(11, "message.updated", T3Sample.message("middle", "3", at: 3)))
            #expect(state.messages.map(\.id) == ["early", "middle", "late"])
        }

        @Test func onlyAnswerableQuestionsAreOffered() throws {
            let open = try T3Sample.state(
                T3Sample.snapshot(
                    requests: [T3Sample.request("r")], items: [T3Sample.question(request: "r")]))
            #expect(open.openQuestion?.questions.first?.options.map(\.label) == ["Blue", "Green"])
            #expect(open.needsT3Code == nil)
            let dead = try T3Sample.state(
                T3Sample.snapshot(
                    requests: [T3Sample.request("r", capability: "not_resumable")],
                    items: [T3Sample.question(request: "r")]))
            #expect(dead.openQuestion == nil)
            #expect(dead.needsT3Code == .question)
            let approval = try T3Sample.state(
                T3Sample.snapshot(
                    requests: [T3Sample.request("a", kind: "command")],
                    items: [
                        #"{"id":"i","type":"approval_request","requestId":"a","prompt":"Run ls"}"#
                    ]))
            #expect(approval.needsT3Code == .approval("Run ls"))
        }
    }

    struct Questions {
        private func draft(several: Bool, count: Int = 1) throws -> T3QuestionDraft {
            let state = try T3Sample.state(
                T3Sample.snapshot(
                    requests: [T3Sample.request("r")],
                    items: [T3Sample.question(request: "r", several: several)]))
            let question = try #require(state.openQuestion?.questions.first)
            return T3QuestionDraft(requestID: "r", questions: Array(repeating: question, count: count))
        }

        @Test func oneChoiceAnswersAtOnce() throws {
            var draft = try draft(several: false)
            draft.choose(7)
            #expect(draft.completed == nil)
            draft.choose(1)
            #expect(draft.completed == ["colour": .one("Green")])
        }

        @Test func severalChoicesWaitUntilSubmitted() throws {
            var draft = try draft(several: true)
            let early = draft.submitTicked()
            #expect(!early)
            draft.choose(1)
            draft.choose(0)
            #expect(draft.completed == nil)
            let submitted = draft.submitTicked()
            #expect(submitted)
            #expect(draft.completed == ["colour": .several(["Blue", "Green"])])
        }

        @Test func typedWordsAnswerToo() throws {
            var draft = try draft(several: false, count: 2)
            let blank = draft.write("   ")
            let written = draft.write(" Red ")
            #expect(!blank)
            #expect(written)
            #expect(draft.completed == nil)
            #expect(draft.index == 1)
        }
    }

    struct Threads {
        @Test func theListLeavesOutWhatNobodyWouldPick() throws {
            func thread(_ id: String, _ extra: String = "") -> String {
                #"{"id":"\#(id)","title":"\#(id)","projectId":"p","updatedAt":"\#(T3Sample.start)"\#(extra)}"#
            }
            let json = """
                {"projects":[{"id":"p","title":"Allotment"}],"threads":[\(thread("Beds")),\
                \(thread("Old", #","archivedAt":"2026-01-01T00:00:00Z""#)),\
                \(thread("Helper", #","lineage":{"relationshipToParent":"subagent"}"#)),\
                \(thread("Pinned", #","pinnedAt":"2026-01-01T00:00:00Z""#)),{"id":"broken"}]}
                """
            let list = try JSONDecoder.t3.decode(T3ThreadList.self, from: Data(json.utf8))
            #expect(list.threads.map(\.id) == ["Pinned", "Beds"])
            #expect(list.matching("bed").map(\.id) == ["Beds"])
            #expect(list.matching("allot").count == 2)
            #expect(list.matching("zzz").isEmpty)
        }
    }
}
