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
                .font(NetlasTheme.TypeScale.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520)
        }
    }

    private var templateGrid: some View {
        WorkspaceTemplateGrid(store: store, footerStyle: .chips)
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    store.showNewProjectSheet = true
                } label: {
                    Label("新建首个\(store.vocabulary.projectNoun)", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    store.beginLedgerImportFromPanel()
                } label: {
                    Label("从旧版手工台账迁移导入 (.xlsx)…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Button {
                store.loadDemoDataForCurrentTemplate()
            } label: {
                Label("载入「\(store.data.workspaceTemplate.title)」示范案例体验", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .padding(.top, 4)
    }
}
