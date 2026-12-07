import Foundation
import Darwin
import UIKit

struct WiFiPreset: Codable, Equatable {
    let ssid: String
    var channel: UInt8
    var isOpen: Bool
}

enum WiFiPresetStore {
    private static let presetsKey = "wifiPresets.v1"
    private static let selectedKey = "selectedWiFiPreset"

    static func presets() -> [WiFiPreset] {
        var values: [WiFiPreset] = []
        if let data = UserDefaults.standard.data(forKey: presetsKey),
           let decoded = try? JSONDecoder().decode([WiFiPreset].self, from: data) {
            values = decoded
        }
        if UserDefaults.standard.data(forKey: presetsKey) == nil, let legacy = UserDefaults.standard.string(forKey: "wifiSSID"), !legacy.isEmpty {
            let channel = UInt8(UserDefaults.standard.object(forKey: "wifiChannel") as? Int ?? 36)
            values = [WiFiPreset(ssid: legacy, channel: channel, isOpen: false)]
            persist(values)
            UserDefaults.standard.set(legacy, forKey: selectedKey)
        }
        return values.sorted { $0.ssid.localizedStandardCompare($1.ssid) == .orderedAscending }
    }

    static func selected() -> WiFiPreset? {
        let values = presets()
        guard !values.isEmpty else { return nil }
        let selected = UserDefaults.standard.string(forKey: selectedKey)
        return values.first { $0.ssid == selected } ?? values.first
    }

    static func upsert(ssid: String, channel: UInt8, isOpen: Bool) {
        var values = presets()
        if let index = values.firstIndex(where: { $0.ssid == ssid }) {
            values[index].channel = channel; values[index].isOpen = isOpen
        } else {
            values.append(WiFiPreset(ssid: ssid, channel: channel, isOpen: isOpen))
        }
        persist(values)
        UserDefaults.standard.set(ssid, forKey: "wifiSSID")
        UserDefaults.standard.set(Int(channel), forKey: "wifiChannel")
        UserDefaults.standard.set(ssid, forKey: selectedKey)
    }

    static func select(_ ssid: String) {
        guard presets().contains(where: { $0.ssid == ssid }) else { return }
        UserDefaults.standard.set(ssid, forKey: selectedKey)
    }

    static func remove(_ ssid: String) {
        let values = presets().filter { $0.ssid != ssid }
        persist(values)
        if UserDefaults.standard.string(forKey: "wifiSSID") == ssid {
            UserDefaults.standard.removeObject(forKey: "wifiSSID")
            UserDefaults.standard.removeObject(forKey: "wifiChannel")
        }
        if UserDefaults.standard.string(forKey: selectedKey) == ssid {
            UserDefaults.standard.set(values.first?.ssid, forKey: selectedKey)
        }
    }

    private static func persist(_ values: [WiFiPreset]) {
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: presetsKey)
        }
    }
}

// MARK: - 5G 流量助手（投屏走车机 Wi-Fi，上网走手机 5G）
enum CellularTrafficAssistant {
    struct NetworkSnapshot {
        let wifiIP: String?
        let subnetMask: String
        let cellularActive: Bool
    }

    static func currentSnapshot() -> NetworkSnapshot {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else {
            return NetworkSnapshot(wifiIP: nil, subnetMask: "255.255.255.0", cellularActive: false)
        }
        defer { freeifaddrs(first) }

        var wifiIP: String?
        var subnetMask = "255.255.255.0"
        var cellularActive = false
        var current = first

        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let flags = entry.pointee.ifa_flags
            guard flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_LOOPBACK) == 0,
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: entry.pointee.ifa_name)
            if name.hasPrefix("pdp_ip") {
                cellularActive = true
            } else if name == "en0" {
                let ip = numericHost(from: addr)
                if !ip.isEmpty, !ip.hasPrefix("169.254."), !ip.hasPrefix("0.") {
                    wifiIP = ip
                    if let maskAddr = entry.pointee.ifa_netmask {
                        let mask = numericHost(from: maskAddr)
                        if !mask.isEmpty { subnetMask = mask }
                    }
                }
            }
        }
        return NetworkSnapshot(wifiIP: wifiIP, subnetMask: subnetMask, cellularActive: cellularActive)
    }

    private static func numericHost(from addr: UnsafeMutablePointer<sockaddr>) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return status == 0 ? String(cString: host) : ""
    }

    static func presentGuide(from presenter: UIViewController) {
        let snap = currentSnapshot()
        let title = "5G 流量助手（免车机流量）"
        let message: String
        if let ip = snap.wifiIP {
            let statusLine = snap.cellularActive ? "当前状态：已检测到手机蜂窝数据可用" : "当前状态：请确认手机已开启 5G/4G 流量"
            message = """
            \(statusLine)

            本机 Wi-Fi IP：\(ip)
            子网掩码：\(snap.subnetMask)
            路由器：留空不填

            只需设置一次，以后上车永久走手机 5G：
            1. 打开手机「设置」→「无线局域网」
            2. 点车机 Wi-Fi 右边的「i」→「配置 IP」→ 选「手动」
            3. 填入上方 IP 和子网掩码，路由器留空，点存储即可。
            """
        } else {
            message = "未检测到 Wi-Fi 连接。\n\n请先让手机连上车机 Wi-Fi，再点开本助手自动读取 IP 参数。"
        }

        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        if let ip = snap.wifiIP {
            alert.addAction(UIAlertAction(title: "一键复制 IP 地址", style: .default) { _ in
                UIPasteboard.general.string = ip
            })
        }
        alert.addAction(UIAlertAction(title: "前往手机设置", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        presenter.present(alert, animated: true)
    }
}
