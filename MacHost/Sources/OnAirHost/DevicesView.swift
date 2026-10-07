import HostCore
import SwiftUI

/// Paired devices (role, link, last seen) and pairing a new one.
struct DevicesView: View {
    let host: Host

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard {
                    DevicesList(host: host, compact: false)
                }
                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HostPairingCard(host: host)
                        Text("Scan the code with OnAir on your iPhone, then approve each device here on the Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
        }
    }
}
