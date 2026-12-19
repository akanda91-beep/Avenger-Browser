import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = BrowserViewModel()
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Top Address & Navigation Bar
            HStack(spacing: 10) {
                Button(action: viewModel.goBack) {
                    Image(systemName: "chevron.left")
                }
                .disabled(!viewModel.canGoBack)

                Button(action: viewModel.goForward) {
                    Image(systemName: "chevron.right")
                }
                .disabled(!viewModel.canGoForward)

                TextField("Enter URL or search...", text: $viewModel.urlString)
                    .textFieldStyle(.plain)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($isAddressFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(8)
                    .onSubmit {
                        isAddressFocused = false
                        viewModel.load(input: viewModel.urlString)
                    }

                Button(action: viewModel.reload) {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            // Thin Loading Progress Bar
            if viewModel.isLoading {
                ProgressView(value: viewModel.progress)
                    .progressViewStyle(.linear)
                    .frame(height: 2)
            }

            // Full-Screen Desktop WebView
            DesktopWebView(viewModel: viewModel)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}
