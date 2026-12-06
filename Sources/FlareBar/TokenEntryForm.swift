import AppKit
import SwiftUI
import FlareCore

/// 菜单面板与设置共用的 token 粘贴表单（方向 A · Tahoe Glass Utility）。
/// - `compact == false`（首次启动引导）：顶部应用图标 + 纵向双模板卡片（Deploy & Rollback 推荐在前）。
/// - `compact == true`（设置页 Accounts 卡片内）：双列紧凑模板卡片 + Keychain 信任标签 + 粘贴输入框。
struct TokenEntryForm: View {
    var model: AppModel
    var guidance: String
    var compact: Bool = false
    @State private var tokenInput = ""
    @State private var adding = false
    @State private var addError: String?
    @State private var showChecklist = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            if !compact {
                onboardingHero
            }

            if compact {
                compactPresetGrid
            } else {
                onboardingPresetCards
            }

            if !compact {
                keychainTrustPill
            }

            tokenInputSection

            if adding {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(TokenOnboarding.validatingStatus)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
            }

            if let addError {
                inlineFeedback(addError, style: .error)
            }
            if let admissionError = model.tokenOnboarding.formAdmissionError {
                inlineFeedback(admissionError, style: .error)
            }
            if let notice = model.tokenOnboarding.formAdmissionNotice {
                inlineFeedback(notice, style: .success)
            }

            if compact {
                HStack(spacing: 10) {
                    TahoePrimaryButton(
                        title: TokenOnboarding.saveButtonTitle(isValidating: adding),
                        disabled: TokenOnboarding.isSaveDisabled(token: tokenInput, isValidating: adding)
                    ) {
                        submit()
                    }
                    Text("Validated on save · Never leaves Mac")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TahoeColor.inkTertiary)
                        .lineLimit(1)
                }
            } else {
                TahoePrimaryButton(
                    title: TokenOnboarding.saveButtonTitle(isValidating: adding),
                    fullWidth: true,
                    disabled: TokenOnboarding.isSaveDisabled(token: tokenInput, isValidating: adding)
                ) {
                    submit()
                }
            }

            checklistDisclosure
        }
    }

    // MARK: - 首次启动头图

    private var onboardingHero: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text("Welcome to FlareBar")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(TahoeColor.inkPrimary)
            Text(guidance)
                .font(.system(size: 11.5))
                .foregroundStyle(TahoeColor.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 2)
    }

    // MARK: - 首次启动双模板卡片（纵向）

    private var onboardingPresetCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            TahoeSectionKicker(String(localized: "Step 1 · Create a scoped token"))

            // 推荐：Deploy & Rollback
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Deploy & Rollback")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                    Spacer()
                    TahoePill(text: String(localized: "Recommended"), style: .ember)
                }
                Text("Pages Edit + Account Settings Read")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(TahoeColor.inkSecondary)
                Button {
                    openURL(TokenOnboarding.createEditTokenURL)
                } label: {
                    HStack(spacing: 4) {
                        Text("Create on Cloudflare")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TahoeColor.brandEmber)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(TahoeColor.brandEmberSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(TahoeColor.brandEmberBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(TokenOnboarding.editTokenLinkTitle)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 12, border: TahoeColor.brandEmberBorder)

            // 只读：Monitoring Only
            VStack(alignment: .leading, spacing: 6) {
                Text("Monitoring Only (Read-only)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TahoeColor.inkPrimary)
                Text("Pages Read + Account Settings Read")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(TahoeColor.inkSecondary)
                Button {
                    openURL(TokenOnboarding.createReadTokenURL)
                } label: {
                    HStack(spacing: 4) {
                        Text("Create on Cloudflare")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TahoeColor.inkPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(TokenOnboarding.readTokenLinkTitle)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 12)
        }
    }

    // MARK: - 设置页双列紧凑模板卡片

    private var compactPresetGrid: some View {
        HStack(spacing: 8) {
            Button {
                openURL(TokenOnboarding.createReadTokenURL)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Monitoring Only")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)
                    HStack(spacing: 3) {
                        Text("Pages Read")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TahoeColor.surfaceCardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(TokenOnboarding.readTokenLinkTitle)

            Button {
                openURL(TokenOnboarding.createEditTokenURL)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Deploy & Rollback")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)
                    HStack(spacing: 3) {
                        Text("Pages Edit")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TahoeColor.brandEmber)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.brandEmberSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TahoeColor.brandEmberBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(TokenOnboarding.editTokenLinkTitle)
        }
    }

    // MARK: - Keychain 信任标签

    private var keychainTrustPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TahoeColor.statusLive)
            Text("macOS Keychain only · Sent to api.cloudflare.com")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(TahoeColor.statusLive)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TahoeColor.statusLiveSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(TahoeColor.statusLiveBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Token 输入框

    private var tokenInputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if compact {
                HStack(spacing: 6) {
                    Text("Cloudflare API Token")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TahoeColor.inkSecondary)
                    Spacer()
                    Text("Keychain only · api.cloudflare.com")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(TahoeColor.statusLive)
                        .lineLimit(1)
                }
            } else {
                TahoeSectionKicker(String(localized: "Step 2 · Paste API token"))
            }

            HStack(spacing: 6) {
                SecureField("Cloudflare API Token", text: $tokenInput, prompt: Text("Paste your Cloudflare API token"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(TahoeColor.inkPrimary)
                    .onSubmit { submit() }
                Button("Paste") {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        tokenInput = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(TahoeColor.brandEmber)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 1)
            )

            if !compact {
                Text("Token is validated against your Cloudflare accounts on save.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(TahoeColor.inkTertiary)
            }
        }
    }

    // MARK: - 权限清单折叠

    private var checklistDisclosure: some View {
        DisclosureGroup(isExpanded: $showChecklist) {
            Text(TokenOnboarding.permissionChecklist)
                .font(.system(size: 11))
                .foregroundStyle(TahoeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        } label: {
            Text("Required permission checklist & token security")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(TahoeColor.inkSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(TahoeColor.surfaceElevated.opacity(compact ? 0.65 : 0.9), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(TahoeColor.surfaceCardBorder, lineWidth: 0.75)
        )
    }

    private enum FeedbackStyle { case error, success }

    private func inlineFeedback(_ message: String, style: FeedbackStyle) -> some View {
        let fg = style == .error ? TahoeColor.statusFailed : TahoeColor.statusLive
        let bg = style == .error ? TahoeColor.statusFailedSoft : TahoeColor.statusLiveSoft
        let border = style == .error ? TahoeColor.statusFailedBorder : TahoeColor.statusLiveBorder
        return Text(message)
            .font(.system(size: 11.5))
            .foregroundStyle(fg)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))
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
