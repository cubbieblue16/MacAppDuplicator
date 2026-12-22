import SwiftUI

struct NewShortcutWizard: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var model: WizardModel
    /// Set once `onAppear` has built the model, so a second `onAppear` in the same presentation keeps the user's progress.
    @State private var isSetUp = false

    init() {
        _model = State(initialValue: WizardModel())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("New Shortcut").font(.headline)
                Spacer()
                Text("Step \(model.stepNumber) of \(model.steps.count)").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                switch model.step {
                case .kind: KindStep(model: model)
                case .target:
                    switch model.kind {
                    case .webApp: WebTargetStep(model: model)
                    case .file, .folder: FileTargetStep(model: model)
                    case .cli: CommandTargetStep(model: model)
                    case .app: TargetStep(model: model)
                    }
                case .identity: IdentityStep(model: model)
                case .data:
                    if model.kind == .cli { CommandDataStep(model: model) } else { DataStep(model: model) }
                case .webOptions: WebAppOptionsStep(model: model)
                case .review: ReviewStep(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let error = model.createError {
                    Label(error, systemImage: "xmark.octagon").foregroundStyle(.red).font(.caption).lineLimit(2)
                }
                Spacer()
                if model.step != .kind {
                    Button("Back") { model.back() }.disabled(model.isCreating)
                }
                if model.isLastStep {
                    Button {
                        create()
                    } label: {
                        if model.isCreating { ProgressView().controlSize(.small) } else { Text("Create") }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canAdvance)
                } else {
                    Button("Next") { model.next() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canAdvance)
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .onAppear {
            // The environment is available from here on: build the model once per presentation with the profile
            // lookup and the dropped app, if any.
            guard !isSetUp else { return }
            isSetUp = true
            model = WizardModel(prefillTarget: appState.wizardPrefillTarget,
                                takenSlugs: SlugAllocator.takenSlugs(in: appState.library.records),
                                dataPathsInUse: appState.dataPathsInUse(),
                                home: appState.home,
                                profileLookup: { [appState] in appState.profile(forBundleIdentifier: $0) },
                                webAppPresets: appState.profiles.webAppPresets,
                                userAgentResolver: { ProfilesModel.userAgentPreset(for: $0) })
            appState.wizardPrefillTarget = nil
        }
    }

    private func create() {
        model.isCreating = true
        model.createError = nil
        Task {
            let url = await appState.create(config: model.makeConfig(), webIconData: model.webIconPayload)
            model.isCreating = false
            if url != nil {
                dismiss()
            } else {
                if let error = appState.pendingError {
                    model.createError = error.context.isEmpty ? error.message : "\(error.context): \(error.message)"
                } else {
                    model.createError = "Could not create the shortcut."
                }
                appState.pendingError = nil
            }
        }
    }
}
