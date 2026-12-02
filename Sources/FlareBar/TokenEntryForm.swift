import SwiftUI
import FlareCore

/// 菜单面板与设置共用的 token 粘贴表单。
struct TokenEntryForm: View {
    var model: AppModel
    var guidance: String
    @State private var tokenInput = ""
    @State private var adding = false
    @State private var addError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(guidance)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Link(destination: TokenOnboarding.createReadTokenURL) {
                Text(TokenOnboarding.readTokenLinkTitle)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Link(destination: TokenOnboarding.createEditTokenURL) {
                Text(TokenOnboarding.editTokenLinkTitle)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(TokenOnboarding.permissionChecklist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Cloudflare API Token", text: $tokenInput, prompt: Text("Cloudflare API Token"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            if adding {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(TokenOnboarding.validatingStatus)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let addError {
                Text(addError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let admissionError = model.tokenOnboarding.formAdmissionError {
                Text(admissionError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.tokenOnboarding.formAdmissionNotice {
                Text(notice).font(.caption).foregroundStyle(.green)
            }
            Button(TokenOnboarding.saveButtonTitle(isValidating: adding)) { submit() }
                .disabled(TokenOnboarding.isSaveDisabled(token: tokenInput, isValidating: adding))
        }
    }

    private func submit() {
        guard !TokenOnboarding.isSaveDisabled(token: tokenInput, isValidating: adding) else { return }
        adding = true
        addError = nil
        Task {
            defer { adding = false }
            do {
                let connected = try await model.addToken(tokenInput)
                // 0 个账号 = 没接上：保留输入，红字由 snapshot.formAdmissionError 呈现
                if !connected.isEmpty { tokenInput = "" }
            } catch {
                addError = AppModel.addTokenErrorMessage(error)
            }
        }
    }
}
