import SwiftUI

// MOSS Radio: range-test the link to a Seed Vault, and read Wikipedia from it,
// through a MeshCore radio on Bluetooth. Part of MOSS (github.com/Obsideaock/MOSS).

let appVersion = "0.2.0"

enum AppTab: Hashable {
    case read, range, radio, vault
}

@main
struct MossRadioApp: App {
    @StateObject private var link: RadioLink
    @StateObject private var client: MossClient
    @StateObject private var location: LocationService
    @StateObject private var tester: RangeTester
    @StateObject private var library: Library
    @StateObject private var pages: PageStore
    @StateObject private var shelf: Shelf
    @State private var tab: AppTab = .read

    init() {
        let link = RadioLink()
        let location = LocationService()
        let client = MossClient(link: link)
        let library = Library()
        let pages = PageStore()
        _link = StateObject(wrappedValue: link)
        _location = StateObject(wrappedValue: location)
        _client = StateObject(wrappedValue: client)
        _tester = StateObject(wrappedValue: RangeTester(link: link, location: location))
        _library = StateObject(wrappedValue: library)
        _pages = StateObject(wrappedValue: pages)
        _shelf = StateObject(wrappedValue: Shelf(client: client, library: library, pages: pages, link: link))
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                ReadView(showRadio: { tab = .radio })
                    .tabItem { Label("Read", systemImage: "book") }
                    .tag(AppTab.read)
                RangeView()
                    .tabItem { Label("Range", systemImage: "map") }
                    .tag(AppTab.range)
                RadioView()
                    .tabItem { Label("Radio", systemImage: "antenna.radiowaves.left.and.right") }
                    .tag(AppTab.radio)
                VaultView()
                    .tabItem { Label("Vault", systemImage: "leaf") }
                    .tag(AppTab.vault)
            }
            .tint(Theme.accent)
            .background(Theme.bg.ignoresSafeArea())
            .environmentObject(link)
            .environmentObject(client)
            .environmentObject(location)
            .environmentObject(tester)
            .environmentObject(library)
            .environmentObject(pages)
            .environmentObject(shelf)
        }
    }
}

/// "12 s ago", "3 min ago"
func ago(_ date: Date) -> String {
    let s = Int(Date().timeIntervalSince(date))
    if s < 60 { return "\(max(s, 0)) s ago" }
    if s < 3600 { return "\(s / 60) min ago" }
    return date.formatted(date: .omitted, time: .shortened)
}

func signalText(snr: Double?, rssi: Int?) -> String {
    var parts: [String] = []
    if let s = snr { parts.append(String(format: "SNR %.1f dB", s)) }
    if let r = rssi { parts.append("RSSI \(r) dBm") }
    return parts.isEmpty ? "signal unknown" : parts.joined(separator: " · ")
}

func distanceText(_ metres: Double?) -> String {
    guard let m = metres else { return "" }
    if m < 1000 { return String(format: "%.0f m", m) }
    return String(format: "%.2f km", m / 1000)
}
