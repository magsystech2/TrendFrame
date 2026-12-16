import PhotosUI
import SwiftUI
import UIKit

/// Template detail: live motion preview on the user's own photo, and a bottom bar with
/// the next step: photo sources (Library / Camera / Sample) until a photo is chosen,
/// then Generate (with quota / early-access gating).
struct TemplateDetailView: View {
    let template: MotionTemplate
    /// The user's photo, owned by the gallery so it carries over between templates.
    @Binding var photo: UIImage?

    @Environment(AppModel.self) private var app

    /// This template's sample photo, when the user taps Sample (not carried over).
    @State private var sample: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    /// Identifies the newest photo request, so a slow library load can't overwrite a newer choice.
    @State private var photoRequest = UUID()
    @State private var isLoadingPhoto = false
    @State private var photoError: String?

    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var showPaywall = false
    @State private var generationJob: GenerationJob?

    private var isLocked: Bool { template.isEarlyAccess && !app.isPro }

    /// What the preview shows and what gets generated.
    private var chosenPhoto: UIImage? { sample ?? photo }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    preview(height: Self.previewHeight(visibleHeight: proxy.size.height))
                    info
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // The action bar replaces the tab bar here, so the two never stack.
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .photosPicker(isPresented: $showLibrary, selection: $pickerItem, matching: .images, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await loadPhoto(item) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in chooseOwnPhoto(image) }
                .ignoresSafeArea()
        }
        .fullScreenCover(item: $generationJob) { job in
            GenerationFlowView(template: job.template, photo: job.photo)
                .environment(app)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView().environment(app)
        }
        .alert("Photo unavailable", isPresented: Binding(get: { photoError != nil }, set: { if !$0 { photoError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photoError ?? "")
        }
    }

    /// Big enough to judge the motion, small enough that the name shows without scrolling.
    private static func previewHeight(visibleHeight: CGFloat) -> CGFloat {
        min(500, max(260, visibleHeight - 150))
    }

    // MARK: Preview

    private func preview(height: CGFloat) -> some View {
        let image = chosenPhoto.map { Image(uiImage: $0) } ?? ArtworkCache.image(for: template)
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        return MotionPreview(image: image, motion: template.motion, duration: template.duration)
            .id(chosenPhoto) // restart the loop + crossfade when the photo changes
            .transition(.opacity)
            // A definite 9:16 size: exactly the framing that gets exported.
            .frame(width: (height * 9 / 16).rounded(), height: height)
            .overlay(alignment: .topLeading) {
                Label(previewCaption, systemImage: "play.circle.fill")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .padding(12)
            }
            .overlay {
                if isLoadingPhoto {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.3))
                }
            }
            .clipShape(shape)
            .shadow(color: template.accent.opacity(0.35), radius: 30, y: 16)
            .animation(.easeInOut(duration: 0.35), value: chosenPhoto)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(template.name) live motion preview, \(previewCaption)")
    }

    private var previewCaption: String {
        if sample != nil { return "Sample photo" }
        if photo != nil { return "Your photo" }
        return "Sample preview"
    }

    private var info: some View {
        VStack(spacing: 10) {
            if let badge = template.primaryBadge { TagBadge(kind: badge) }
            Text(template.name)
                .font(.system(.largeTitle, weight: .heavy))
                .fontWidth(.expanded)
                .multilineTextAlignment(.center)
            Text(template.tagline)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            chips
                .padding(.top, 4)
            Text(CameraPicker.isAvailable
                 ? "Portraits and close-ups work best. We crop to 9:16 automatically."
                 : "Camera isn't available here (e.g. in the Simulator). Use Library or Sample.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
        }
    }

    /// One row when it fits; two rows, then one column, at larger text sizes.
    private var chips: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { motionChip; durationChip; ratioChip; usesChip }
            VStack(spacing: 8) {
                HStack(spacing: 8) { motionChip; durationChip }
                HStack(spacing: 8) { ratioChip; usesChip }
            }
            VStack(spacing: 8) { motionChip; durationChip; ratioChip; usesChip }
        }
    }

    private var motionChip: some View {
        infoChip(template.motion.label, systemImage: "camera.metering.center.weighted", spoken: "Motion: \(template.motion.label)")
    }

    private var durationChip: some View {
        infoChip("\(Int(template.duration))s", systemImage: "timer", spoken: "\(Int(template.duration)) seconds")
    }

    private var ratioChip: some View {
        infoChip("9:16", systemImage: "rectangle.portrait", spoken: "Vertical, 9 by 16")
    }

    private var usesChip: some View {
        infoChip(template.usesLabel, systemImage: "person.2.fill", spoken: "\(template.usesLabel) uses this week")
    }

    private func infoChip(_ title: String, systemImage: String, spoken: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemFill), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
    }

    // MARK: Action bar

    private var actionBar: some View {
        VStack(spacing: 8) {
            if isLocked {
                PrimaryButton(title: "Unlock Early Access", systemImage: "lock.open.fill") { showPaywall = true }
            } else if chosenPhoto == nil {
                sourceButtons
            } else {
                HStack(spacing: 10) {
                    changePhotoMenu
                    PrimaryButton(title: "Generate Video", systemImage: "wand.and.stars", isLoading: isLoadingPhoto) { generate() }
                }
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
    }

    /// One tap to the library, the camera, or a built-in sample.
    private var sourceButtons: some View {
        HStack(spacing: 10) {
            sourceButton("Library", systemImage: "photo.on.rectangle.angled", prominent: true) { showLibrary = true }
            sourceButton("Camera", systemImage: "camera.fill", enabled: CameraPicker.isAvailable) { showCamera = true }
            sourceButton("Sample", systemImage: "sparkles") { useSample() }
        }
    }

    private func sourceButton(
        _ title: String,
        systemImage: String,
        prominent: Bool = false,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(
                prominent ? Color.brandFill : Color(.secondarySystemFill),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled || isLoadingPhoto)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title == "Sample" ? "Use a sample photo" : "Choose from \(title)")
    }

    private var changePhotoMenu: some View {
        Menu {
            Button { showLibrary = true } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle.angled")
            }
            if CameraPicker.isAvailable {
                Button { showCamera = true } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }
            Button { useSample() } label: {
                Label("Use Sample Photo", systemImage: "sparkles")
            }
        } label: {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 56, height: 56)
                .background(Color(.secondarySystemFill), in: Circle())
                .contentShape(Circle())
        }
        .disabled(isLoadingPhoto)
        .accessibilityLabel("Change photo")
    }

    private var footnote: String {
        if app.isPro { return "Pro · unlimited · priority queue · \(app.effectiveQuality.label)" }
        if isLocked { return "Early-access templates are part of TrendFrame Pro" }
        let left = app.remainingFreeGenerations
        return left == 0
            ? "You've used today's free videos. Resets at midnight."
            : "\(left) of \(AppModel.freeDailyLimit) free videos left today · ready in under 30s"
    }

    private func generate() {
        guard let photo = chosenPhoto else { return }
        app.refreshDailyUsage() // the day may have rolled over while the app stayed open
        guard app.canGenerate else {
            showPaywall = true
            return
        }
        generationJob = GenerationJob(template: template, photo: photo)
    }

    // MARK: Photo loading

    private func loadPhoto(_ item: PhotosPickerItem) async {
        let request = UUID()
        photoRequest = request
        isLoadingPhoto = true
        defer {
            if photoRequest == request { isLoadingPhoto = false }
            pickerItem = nil
        }
        do {
            let image = try await ImageLoader.load(item)
            guard photoRequest == request else { return } // a newer choice replaced this one
            setOwnPhoto(image)
        } catch {
            guard photoRequest == request else { return }
            photoError = error.localizedDescription
        }
    }

    /// Camera photos arrive at once and replace any library load still in flight.
    private func chooseOwnPhoto(_ image: UIImage) {
        photoRequest = UUID()
        isLoadingPhoto = false
        setOwnPhoto(image)
    }

    private func setOwnPhoto(_ image: UIImage) {
        withAnimation(.easeInOut(duration: 0.35)) {
            sample = nil
            photo = image
        }
    }

    private func useSample() {
        photoRequest = UUID()
        isLoadingPhoto = false
        guard let image = ArtworkCache.samplePhoto(for: template) else { return }
        withAnimation(.easeInOut(duration: 0.35)) { sample = image }
    }
}

/// Identifies one generation run so `fullScreenCover(item:)` gets a fresh flow each time.
struct GenerationJob: Identifiable {
    let id = UUID()
    let template: MotionTemplate
    let photo: UIImage
}

#Preview {
    NavigationStack {
        TemplateDetailView(template: TemplateCatalog.all[0], photo: .constant(nil))
    }
    .environment(AppModel())
}
