import SwiftUI
import PhotosUI

struct CameraPreview: UIViewRepresentable {
    let cam: CameraManager
    func makeUIView(context: Context) -> PreviewLayerView {
        let v = PreviewLayerView()
        cam.previewView = v
        return v
    }
    func updateUIView(_ uiView: PreviewLayerView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var cam = CameraManager()
    @State private var showSettings = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var baseZoom: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                topBar
                ZStack {
                    CameraPreview(cam: cam)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { cam.setZoom(baseZoom * $0) }
                                .onEnded { _ in baseZoom = cam.zoom }
                        )
                    if cam.denied {
                        Text("Camera access is off.\nTurn it on in Settings.")
                            .multilineTextAlignment(.center)
                            .foregroundColor(.white)
                    }
                    if let m = cam.message {
                        VStack {
                            Spacer()
                            Text(m)
                                .font(.footnote.bold())
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(.bottom, 12)
                        }
                        .transition(.opacity)
                    }
                    if cam.zoom > 1.05 {
                        VStack {
                            HStack {
                                Text(String(format: "%.1fx", cam.zoom))
                                    .font(.caption.bold())
                                    .padding(6)
                                    .background(.ultraThinMaterial, in: Capsule())
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(8)
                    }
                }
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))

                Text(cam.preset.blurb)
                    .font(.caption)
                    .foregroundColor(.gray)

                presetBar
                bottomBar
            }
            .padding(.horizontal, 8)
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: cam.message)
        .onAppear { cam.start() }
        .sheet(isPresented: $showSettings) { SettingsView(cam: cam) }
        .onChange(of: pickerItem) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    cam.process(data: data)
                }
                pickerItem = nil
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 22) {
            Button {
                cam.flashOn.toggle()
            } label: {
                Image(systemName: cam.flashOn ? "bolt.fill" : "bolt.slash")
                    .foregroundColor(cam.flashOn ? .yellow : .white)
            }
            Button {
                cam.adj.stamp.toggle()
            } label: {
                Image(systemName: "calendar")
                    .foregroundColor(cam.adj.stamp ? .orange : .white)
            }
            Spacer()
            Text(cam.preset.name).font(.headline)
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
            Button { cam.flip() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
            }
        }
        .font(.title3)
        .foregroundColor(.white)
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private var presetBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(LookPreset.all) { p in
                    Button {
                        cam.preset = p
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text(p.name)
                            .font(.footnote.bold())
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(cam.preset == p ? Color.orange : Color.white.opacity(0.12), in: Capsule())
                            .foregroundColor(cam.preset == p ? .black : .white)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var bottomBar: some View {
        HStack {
            Button {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            } label: {
                Group {
                    if let t = cam.thumb {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Spacer()
            Button {
                cam.capture()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 78, height: 78)
                    Circle().fill(Color.white).frame(width: 64, height: 64)
                }
            }
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Image(systemName: "photo.on.rectangle")
                    .font(.title2)
                    .foregroundColor(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }
}

struct SettingsView: View {
    @ObservedObject var cam: CameraManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section("Exposure") {
                    Slider(value: Binding(get: { Double(cam.exposureBias) },
                                          set: { cam.setExposure(Float($0)) }), in: -2...2)
                }
                Section("Look strength") {
                    row("Grain", $cam.adj.grain)
                    row("Bloom", $cam.adj.bloom)
                    row("Vignette", $cam.adj.vignette)
                    row("Light leak", $cam.adj.leak)
                    row("Fade", $cam.adj.fade)
                }
                Section {
                    Toggle("Date stamp", isOn: $cam.adj.stamp)
                    Button("Reset") { cam.adj = Adjustments(); cam.setExposure(0) }
                }
            }
            .navigationTitle("Adjust")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.footnote).foregroundColor(.secondary)
            Slider(value: value, in: 0...2)
        }
    }
}
