import SwiftUI

/// 空工作区首启引导：选择行业模板，新建首个项目，或直接载入当前行业示范案例。
struct EmptyWorkspaceWelcomeView: View {
    let store: AppStore

    var body: some View {
        ZStack {
            WarmCanvasBackground()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    header
                    templateGrid
                    actionBar
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 28)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 54, height: 54)
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Text("欢迎使用 Netlas")
                .font(.system(size: 24, weight: .semibold))

            Text("选择适合你的工作区模板，再新建首个\(store.vocabulary.projectNoun)或载入示范案例体验跨项目关联与期限提醒。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520)
        }
    }

    private var templateGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
            spacing: 12
        ) {
            ForEach(WorkspaceTemplate.allCases) { template in
                templateCard(template)
            }
        }
    }

    private func templateCard(_ template: WorkspaceTemplate) -> some View {
        let selected = store.data.workspaceTemplate == template
        let vocabulary = template.vocabulary

        return Button {
            store.setWorkspaceTemplate(template)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: template.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(template.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                Text(template.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                HStack(spacing: 5) {
                    chip(vocabulary.projectNoun)
                    chip(vocabulary.codeLabel)
                    chip(vocabulary.hardDeadlineLabel)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .background(
                selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.16),
                        lineWidth: selected ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
        .help("切换为「\(template.title)」工作区模板")
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                store.showNewProjectSheet = true
            } label: {
                Label("新建首个\(store.vocabulary.projectNoun)", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
                store.loadDemoDataForCurrentTemplate()
            } label: {
                Label("载入「\(store.data.workspaceTemplate.title)」示范案例", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                store.beginLedgerImportFromPanel()
            } label: {
                Label("导入案件台账 (.xlsx)…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(.top, 4)
    }
}
