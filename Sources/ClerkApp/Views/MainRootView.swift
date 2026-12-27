import SwiftUI

struct MainRootView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        Group {
            if !viewModel.hasFinishedInitialBootstrap {
                VStack(spacing: 14) {
                    AppIconProvider.swiftUIImage
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                    ProgressView("正在初始化 Clerk…")
                        .controlSize(.regular)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.needsOnboarding {
                OnboardingView(viewModel: viewModel)
            } else {
                MainWorkspaceView(viewModel: viewModel)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.hasFinishedInitialBootstrap)
        .animation(.easeInOut(duration: 0.2), value: viewModel.needsOnboarding)
    }
}
