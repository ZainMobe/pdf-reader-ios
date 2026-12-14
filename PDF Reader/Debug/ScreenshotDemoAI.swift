#if DEBUG
import Foundation

struct ScreenshotDemoAI: AIGenerator {
    let backend: AIBackend = .cloud

    func respond(instructions: String, prompt: String) async throws -> String {
        try? await Task.sleep(for: .milliseconds(600))
        return ScreenshotDemoScript.reply(instructions: instructions, prompt: prompt)
    }

    func stream(instructions: String, prompt: String) -> AsyncThrowingStream<String, Error> {
        ScreenshotDemoScript.stream(ScreenshotDemoScript.reply(instructions: instructions, prompt: prompt))
    }

    func respond<T: AIStructured>(instructions: String, prompt: String, generating: T.Type) async throws -> T {
        try? await Task.sleep(for: .milliseconds(900))
        do {
            return try JSONDecoder().decode(T.self, from: Data(ScreenshotDemoScript.extractedJSON.utf8))
        } catch {
            throw AIError.decodingFailed
        }
    }

    func makeChat(instructions: String) -> any AIChatSession {
        ScreenshotDemoChatSession()
    }
}

final class ScreenshotDemoChatSession: AIChatSession, @unchecked Sendable {
    let backend: AIBackend = .cloud

    func stream(_ prompt: String) -> AsyncThrowingStream<String, Error> {
        ScreenshotDemoScript.stream(ScreenshotDemoScript.chatReply(to: prompt))
    }

    func reset() {}
}

nonisolated enum ScreenshotDemoScript {
    static let chatQuestions = [
        "How much is the deposit and when do I get it back?",
        "Can I have a dog?",
    ]

    static let libraryQuestion = "What does my lease say about deposits?"

    static let extractedJSON = """
        {
          "subject": "Invoice INV-2041 for brand refresh and packaging",
          "dates": ["December 1, 2026 - invoice date", "January 15, 2027 - payment due"],
          "entities": ["Harbor & Pine Studio", "Brightwell Coffee Co."],
          "amounts": ["$4,650.00 subtotal", "$209.25 tax (4.5%)", "$4,859.25 total due"],
          "keyPoints": [
            "Pay $4,859.25 by bank transfer by January 15, 2027",
            "Quote INV-2041 with the payment",
            "Late fee of 1.5 percent per month on overdue balances",
            "Final artwork is released when the invoice is paid in full"
          ]
        }
        """

    static func stream(_ text: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(650))
                var output = ""
                for piece in text.split(separator: " ", omittingEmptySubsequences: false) {
                    if Task.isCancelled { break }
                    output += (output.isEmpty ? "" : " ") + piece
                    continuation.yield(output)
                    try? await Task.sleep(for: .milliseconds(26))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func reply(instructions: String, prompt: String) -> String {
        if instructions.contains("PDF library") {
            return libraryAnswer(prompt: prompt)
        }
        if instructions.contains("summarizer") {
            return prompt.contains("Lease") ? leaseSummary : reportSummary
        }
        return prompt
    }

    static func chatReply(to prompt: String) -> String {
        let question = prompt.lowercased()
        if question.contains("deposit") {
            return """
                The security deposit is **$2,400**, paid before move-in (section 3).

                You get it back **within 31 days of moving out**, less any unpaid rent and repairs beyond normal wear and tear. Any deduction comes with an itemised statement.
                """
        }
        if question.contains("dog") || question.contains("pet") || question.contains("cat") {
            return """
                Yes. Section 5 allows **one cat or one dog under 40 lb** with a one-time pet fee of **$300**. You are responsible for any damage a pet causes.
                """
        }
        if question.contains("notice") || question.contains("end") || question.contains("leave") {
            return "Either side can end the lease at the end of the term with **60 days written notice** (section 7)."
        }
        return leaseSummary
    }

    private static func libraryAnswer(prompt: String) -> String {
        var leaseNumbers: [Int] = []
        var insuranceNumber: Int?
        let pattern = try? NSRegularExpression(pattern: #"\[(\d{1,2})\] From "([^"]+)""#)
        let ns = prompt as NSString
        for match in pattern?.matches(in: prompt, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let number = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let title = ns.substring(with: match.range(at: 2))
            if title.contains("Lease") { leaseNumbers.append(number) }
            if title.contains("Insurance"), insuranceNumber == nil { insuranceNumber = number }
        }
        let first = leaseNumbers.first ?? 1
        let second = leaseNumbers.dropFirst().first ?? first
        var answer = """
            Your lease sets a **security deposit of $2,400**, paid before move-in [\(first)].

            - It is held in a separate account and returned **within 31 days** of move-out [\(first)].
            - Deductions are limited to unpaid rent and repairs beyond normal wear and tear, with an itemised statement [\(second)].
            - A separate one-time **pet fee of $300** applies if you keep a pet [\(second)].
            """
        if let insuranceNumber {
            answer += "\n\nYour home insurance policy does not cover the deposit itself [\(insuranceNumber)]."
        }
        return answer
    }

    private static let reportSummary = """
        Lumen Retail Group grew third-quarter revenue to **$18.4 million**, up 14 percent year on year. The online store drove most of the growth and now brings in 46 percent of sales. Margins improved after supplier contracts were renewed, and faster delivery lifted repeat purchases.

        - **Online orders up 31%** after same-day delivery launched in six new cities.
        - **Gross margin rose to 41.5%** from 38.2%.
        - **Delivery time fell to 1.9 days** after the move to a single warehouse.
        - **Q4 forecast: $21 to $22.5 million**, if holiday stock arrives by November 6.
        """

    private static let leaseSummary = """
        A twelve-month lease for 418 Alder Street, Unit 3B, from January 1 to December 31, 2027. Rent is **$1,850 a month**, due on the 1st, with a **$2,400 security deposit**.

        - **Deposit returned within 31 days** of move-out, less unpaid rent and repairs.
        - **60 days written notice** to end the lease.
        - **One pet allowed** with a one-time $300 fee.
        - **Renters insurance** required, with proof by January 15, 2027.
        """
}
#endif
