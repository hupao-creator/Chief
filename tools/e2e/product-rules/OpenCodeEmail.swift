import Foundation
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
@testable import ChiefHarnessOpenCode

@main struct OpenCodeEmailReplay {
    // Public IDs from Go's projection of execution "exec", form "native", field "email".
    static let interactionID: JSONText = "opencode-interaction-7187a7015f116e2a5693635457c1bc57aa0b63cde19074c3fdac3f5000857322"
    static let questionID: JSONText = "opencode-question-c46c7f5efce155ce2bb29ea02ee9ab89dad3e0ce3394abcf2fcf542861f4c0e6"

    static func fixture(required: Bool, defaultValue: JSONText? = nil) throws -> (OpenCodeNativeForm, PublicInteraction) {
        let form = try PublicQuestionForm(type: .string, required: required, defaultValue: defaultValue.map(JSONValue.string),
                                          optionIDPrefix: "opencode-option-", format: .email)
        let question = PublicInteractionQuestion(id: questionID, prompt: "email", multiple: false,
                                                 allowOther: true, secret: false, form: form, options: [])
        let interaction = PublicInteraction(id: interactionID, kind: .question, title: "Email",
                                           actions: [.init(id: "submit", intent: .submit, label: "Submit"),
                                                     .init(id: "cancel", intent: .cancel, label: "Cancel")], questions: [question])
        var field: [JSONText: JSONValue] = ["key": .text("email"), "type": .text("string"),
                                            "format": .text("email"), "required": .bool(required)]
        field["default"] = defaultValue.map(JSONValue.string)
        let native = JSONValue.object(["kind": .text("form"), "id": .text("native"), "executionId": .text("exec"),
                                       "sessionId": .text("audit"), "title": .text("Email"), "status": .text("pending"),
                                       "fields": .array([.object(field)])])
        return (OpenCodeNativeForm(native)!, interaction)
    }

    static func checkSubmission(_ form: OpenCodeNativeForm, address: JSONText?) throws {
        let request = form.submission(interactionID: interactionID, actionID: "submit")
        let wire = try HarnessRespondRequest(json: JSONValue(data: request.json.encodedData()))
        let expectedAnswers: [JSONText: HarnessResponseAnswer] = address.map { [questionID: .text($0)] } ?? [:]
        precondition(wire.interactionID == interactionID && wire.actionID == "submit" && wire.answers == expectedAnswers)
    }

    @MainActor static func main() throws {
        try prepareIsolatedNativeReplay()
        let samples: [(JSONText, Bool)] = [
            ("a@localhost", false), ("用户@example.com", true), ("a@example.com", true), ("", false),
            ("a@é.中", true), ("e\u{301}@例子.公司", true), ("a@.example", false), ("a@example.", false),
            ("a@b@c.d", false), ("a\u{FEFF}@example.com", false), ("a@ex ample.com", false),
            ("a\u{85}@example.com", true), ("a@example..com", true)
        ]
        for required in [false, true] {
            let (blank, interaction) = try fixture(required: required)
            let emptyQuestionnaire = PublicInteractionQuestionnaire(interaction: interaction, answers: InteractionAnswers())
            precondition(blank.canSubmit == !required && emptyQuestionnaire.canSubmit == !required)
            if !required { try checkSubmission(blank, address: nil) }

            for (address, accepted) in samples {
                var typed = blank
                typed.values["email"] = .string(address)
                let (defaultForm, projected) = try fixture(required: required, defaultValue: address)
                var preset = defaultForm
                precondition(typed.canSubmit == accepted && preset.canSubmit == accepted, address.string)
                if accepted {
                    try checkSubmission(typed, address: address)
                    try checkSubmission(preset, address: address)
                    let replacement: JSONText = "另一个+e\u{301}@Example.com"
                    preset.values["email"] = .string(replacement)
                    precondition(preset.canSubmit)
                    try checkSubmission(preset, address: replacement)
                    preset.values["email"] = .text("")
                    precondition(!preset.canSubmit, "Cleared email default")
                }

                let specs = PublicInteractionQuestionnaire.specs(for: interaction)
                var answers = InteractionAnswers()
                answers.writeOther(specs[0], text: address.string)
                let common = PublicInteractionQuestionnaire(interaction: interaction, answers: answers)
                let defaults = PublicInteractionQuestionnaire(interaction: projected,
                                                             answers: PublicInteractionQuestionnaire.initialAnswers(for: projected))
                for questionnaire in [common, defaults] {
                    precondition(questionnaire.canSubmit == (!required || !address.codeUnits.isEmpty))
                    precondition(questionnaire.answers[questionID] == .single(address))
                }
            }
        }
        print("Checked \(samples.count) addresses as edits and defaults, optional omission, clearing, serialized replies and Chief Bar answers.")
    }
}
