import Foundation
import UIKit
import CoreTelephony
import SwiftSignalKit
import Display
import TelegramCore
import ComponentFlow
import AccountContext
import AlertComponent
import AlertInputFieldComponent

// Debug Settings ▸ SIM Plan Check: asks iOS whether this iPhone has an active cellular plan for a phone number, the
// check India's SIM binding needs (`CTCellularPlanStatus`'s phone-number API, iOS 27+).
// Temporarily stubbed for builds using SDKs prior to iOS 27 (such as Xcode 26.6).

private struct SimPlanStatusCheckReport {
    let verdict: String
    let details: [String]

    var text: String {
        return ([self.verdict, ""] + self.details).joined(separator: "\n")
    }
}

// Country code's first digits and the last two: enough to tell numbers apart in a report or log, not to read one.
private func maskedPhoneNumber(_ number: String) -> String {
    let digits = Array(number.filter(\.isNumber))
    guard digits.count > 4 else {
        return "+" + String(repeating: "•", count: digits.count)
    }
    return "+" + String(digits.prefix(2)) + String(repeating: "•", count: digits.count - 4) + String(digits.suffix(2))
}

// "+", then digits only; nil unless it is a plausible E.164 number.
private func normalizedPhoneNumber(_ value: String) -> String? {
    let digits = value.filter(\.isNumber)
    guard (8 ... 15).contains(digits.count) else {
        return nil
    }
    return "+" + digits
}

private func deviceModelIdentifier() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    return withUnsafeBytes(of: &systemInfo.machine) { buffer in
        String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

private func cellularLinesDescription() -> String {
    let info = CTTelephonyNetworkInfo()
    let radios = info.serviceCurrentRadioAccessTechnology ?? [:]
    if radios.isEmpty {
        return "no line with service"
    }
    return radios.keys.sorted().map { key -> String in
        let radio = radios[key].map { $0.replacingOccurrences(of: "CTRadioAccessTechnology", with: "") } ?? "?"
        return key == info.dataServiceIdentifier ? "\(radio) (data)" : radio
    }.joined(separator: ", ")
}

@MainActor
private func runSimPlanStatusCheck(phoneNumber: String) async -> SimPlanStatusCheckReport {
    let details = [
        "Number: \(maskedPhoneNumber(phoneNumber))",
        "Status: unavailable in this SDK build",
        "Lines: \(cellularLinesDescription())",
        "Device: \(deviceModelIdentifier()), iOS \(UIDevice.current.systemVersion)",
        "Time: \(ISO8601DateFormatter().string(from: Date()))"
    ]
    return SimPlanStatusCheckReport(
        verdict: "UNAVAILABLE: SIM Plan Check APIs require iOS 27 SDK.",
        details: details
    )
}

private func presentSimPlanStatusResult(context: AccountContext, phoneNumber: String, report: SimPlanStatusCheckReport, present: @escaping (ViewController) -> Void) {
    Logger.shared.log("SimPlanCheck", ([report.verdict] + report.details).joined(separator: " | "))

    let controller = AlertScreen(
        context: context,
        configuration: AlertScreen.Configuration(actionAlignment: .vertical),
        content: [
            AnyComponentWithIdentity(id: "title", component: AnyComponent(AlertTitleComponent(title: "SIM Plan Check"))),
            AnyComponentWithIdentity(id: "text", component: AnyComponent(AlertTextComponent(content: .plain(report.text))))
        ],
        actions: [
            .init(title: "Copy", action: {
                UIPasteboard.general.string = report.text
            }),
            .init(title: "Check Again", action: {
                runSimPlanStatusCheckAndPresent(context: context, phoneNumber: phoneNumber, present: present)
            }),
            .init(title: "OK", type: .default)
        ]
    )
    present(controller)
}

private func runSimPlanStatusCheckAndPresent(context: AccountContext, phoneNumber: String, present: @escaping (ViewController) -> Void) {
    Task { @MainActor in
        let report = await runSimPlanStatusCheck(phoneNumber: phoneNumber)
        presentSimPlanStatusResult(context: context, phoneNumber: phoneNumber, report: report, present: present)
    }
}

private func presentSimPlanOtherNumberInput(context: AccountContext, present: @escaping (ViewController) -> Void) {
    let inputState = AlertInputFieldComponent.ExternalState()
    var applyImpl: (() -> Void)?
    let controller = AlertScreen(
        context: context,
        configuration: AlertScreen.Configuration(allowInputInset: true),
        content: [
            AnyComponentWithIdentity(id: "title", component: AnyComponent(AlertTitleComponent(title: "Other Number"))),
            AnyComponentWithIdentity(id: "text", component: AnyComponent(AlertTextComponent(content: .plain("With the country code, for example +91 98765 43210.")))),
            AnyComponentWithIdentity(id: "input", component: AnyComponent(AlertInputFieldComponent(
                context: context,
                initialValue: "+",
                placeholder: "+91 98765 43210",
                hasClearButton: true,
                keyboardType: .phonePad,
                autocapitalizationType: .none,
                autocorrectionType: .no,
                isInitiallyFocused: true,
                externalState: inputState,
                returnKeyAction: {
                    applyImpl?()
                }
            )))
        ],
        actions: [
            .init(title: "Cancel"),
            .init(title: "Check", type: .default, action: {
                applyImpl?()
            }, autoDismiss: false)
        ]
    )
    applyImpl = { [weak controller] in
        guard let phoneNumber = normalizedPhoneNumber(inputState.value) else {
            inputState.animateError()
            return
        }
        controller?.dismiss()
        runSimPlanStatusCheckAndPresent(context: context, phoneNumber: phoneNumber, present: present)
    }
    present(controller)
}

func presentSimPlanStatusCheck(context: AccountContext, present: @escaping (ViewController) -> Void) {
    let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
    |> deliverOnMainQueue).start(next: { peer in
        var accountNumber: String?
        if case let .user(user) = peer, let phone = user.phone {
            accountNumber = normalizedPhoneNumber(phone)
        }

        var actions: [AlertScreen.Action] = []
        if let accountNumber {
            actions.append(.init(title: "Account Number (…\(accountNumber.suffix(2)))", type: .default, action: {
                runSimPlanStatusCheckAndPresent(context: context, phoneNumber: accountNumber, present: present)
            }))
        }
        actions.append(.init(title: "Other Number…", action: {
            presentSimPlanOtherNumberInput(context: context, present: present)
        }))
        actions.append(.init(title: "Cancel"))

        present(AlertScreen(
            context: context,
            configuration: AlertScreen.Configuration(actionAlignment: .vertical),
            content: [
                AnyComponentWithIdentity(id: "title", component: AnyComponent(AlertTitleComponent(title: "SIM Plan Check"))),
                AnyComponentWithIdentity(id: "text", component: AnyComponent(AlertTextComponent(content: .plain("iOS checks whether this iPhone has an active mobile plan for a phone number. The first check of a number asks for permission."))))
            ],
            actions: actions
        ))
    })
}