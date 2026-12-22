import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@Suite struct StatusCardInfoTests {
    private func snapshot(_ json: String) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @Test func eachCardBadgeComesFromTheSnapshotAndDetailsStayReadOnly() throws {
        let snapshot = try snapshot(#"""
            {"hardware":{"model":"MacBook Pro","cpu_model":"Apple M1 Pro","total_ram":"32.0 GB","os_version":"macOS 15.7.3"},
             "uptime":"1d 9h","uptime_seconds":120012,
             "cpu":{"usage":31,"logical_cpu":10,"per_core":[20,30],"per_core_estimated":false,
                    "p_core_count":8,"e_core_count":2,"load1":8,"load5":9.5,"load15":10.5},
             "gpu":[{"name":"Apple M1 Pro","usage":3,"core_count":16,"memory_used":512}],
             "thermal":{"cpu_temp":58.4,"gpu_temp":55,"battery_temp":30.5,"system_power":18.9,"adapter_power":90},
             "memory":{"total":34359738368,"used":26610237440,"used_percent":77.4,"pressure":"warn",
                       "swap_available":true,"swap_used":7460880384,"swap_total":8589934592,
                       "compression_status":"ok","compressed_bytes":1073741824,"wired_bytes":4294967296,"app_estimate_bytes":8589934592},
             "batteries":[{"percent":100,"status":"charged","health":"Check Battery","cycle_count":307,"capacity":83}],
             "disks":[{"mount":"/","device":"/dev/disk3s3s1","used":224607308736,"total":494384795648,
                       "used_percent":45.4,"fstype":"apfs","external":false,"smart_status":"verified"}],
             "network":[{"name":"en0","rx_rate_mbs":1.5,"tx_rate_mbs":0.5},{"name":"utun1"}],
             "network_history":{"rx_history":[0.5],"tx_history":[2.5]}}
            """#)

        let hardware = StatusCardInfoBuilder.hardware(snapshot)
        #expect(hardware.badge == "M1 Pro")
        #expect(hardware.rows.contains { $0.label == "芯片" && $0.value == "Apple M1 Pro" })
        #expect(hardware.rows.contains { $0.label == "CPU 核心数" && $0.value == "10（8 性能 + 2 能效）" })
        #expect(hardware.rows.contains { $0.label == "GPU 核心数" && $0.value == "16 核" })
        #expect(hardware.rows.contains { $0.label == "内存" && $0.value == "32.0 GB" })
        #expect(hardware.rows.contains { $0.label == "macOS" && $0.value == "macOS 15.7.3" })
        #expect(hardware.rows.contains { $0.label == "机型" && $0.value == "MacBook Pro" })
        #expect(hardware.rows.contains { $0.label == "已开机" && $0.value == "1d 9h" })

        let cpu = StatusCardInfoBuilder.cpu(snapshot)
        #expect(cpu.badge == "58°C")
        #expect(cpu.rows.contains { $0.label == "使用率" && $0.value == "31.0%" })
        #expect(cpu.rows.contains { $0.label == "核心分组" && $0.value == "8 性能 · 2 能效" })
        #expect(cpu.rows.contains { $0.label == "温度" && $0.value == "58°C" })
        #expect(cpu.helpText.contains("CPU 详情") && cpu.helpText.contains("温度：58°C"))

        let gpu = StatusCardInfoBuilder.gpu(snapshot)
        #expect(gpu.badge == "55°C")
        #expect(gpu.rows.contains { $0.label == "型号" && $0.value == "Apple M1 Pro" })
        #expect(gpu.rows.contains { $0.label == "核心数" && $0.value == "16 核" })

        let memory = StatusCardInfoBuilder.memory(snapshot)
        #expect(memory.badge == "压力偏高")
        #expect(memory.rows.contains { $0.label == "内存压力" && $0.value == "压力：偏高" })

        let battery = StatusCardInfoBuilder.battery(snapshot)
        #expect(battery.badge == "健康 83%")
        #expect(battery.rows.contains { $0.label == "循环次数" && $0.value == "307 次" })
        #expect(battery.rows.contains { $0.label == "最大容量" && $0.value == "83%" })
        // Go leaves battery_power at 0 when unavailable: the direction must stay unverified.
        #expect(battery.rows.contains { $0.label == "功率方向" && $0.value == "功率方向未核验" })

        let disk = StatusCardInfoBuilder.disk(snapshot)
        #expect(disk.badge == DashboardFormat.bytes(494_384_795_648))
        #expect(disk.rows.contains { $0.label == "挂载点" && $0.value == "/" })
        #expect(disk.rows.contains { $0.label == "SMART" && $0.value == "verified" })
        #expect(disk.rows.contains { $0.label == "类型" && $0.value == "内置" })

        let network = StatusCardInfoBuilder.network(snapshot) { name in
            name == "en0" ? "Wi-Fi" : nil
        }
        #expect(network.badge == "Wi-Fi / utun1")
        #expect(network.rows.contains { $0.label == "接口 en0" && $0.value.contains("Wi-Fi") })
        #expect(network.rows.contains { $0.label == "接口 utun1" && $0.value.contains("utun1") })
        #expect(network.rows.contains { $0.label == "快照历史" && $0.value == "1 个采样" })
        #expect(network.note?.contains("不推断默认路由或活动接口") == true)
    }

    @Test func missingTelemetryNeverBecomesZeroOrAFabricatedValue() throws {
        let empty = try snapshot("{}")
        #expect(StatusCardInfoBuilder.hardware(empty).badge == "硬件信息")
        #expect(StatusCardInfoBuilder.cpu(empty).badge == "温度未采集")
        #expect(StatusCardInfoBuilder.gpu(empty).badge == "温度未采集")
        #expect(StatusCardInfoBuilder.memory(empty).badge == "压力未核验")
        #expect(StatusCardInfoBuilder.battery(empty).badge == "健康未采集")
        #expect(StatusCardInfoBuilder.disk(empty).badge == "未采集")
        #expect(StatusCardInfoBuilder.network(empty) { _ in nil }.badge == "未采集")

        let zeroTemp = try snapshot(#"{"thermal":{"cpu_temp":0,"gpu_temp":0}}"#)
        #expect(StatusCardInfoBuilder.cpu(zeroTemp).badge == "温度未采集")
        #expect(StatusCardInfoBuilder.gpu(zeroTemp).badge == "温度未采集")

        let zeroUptime = try snapshot(#"{"hardware":{"cpu_model":"Apple M2"},"uptime_seconds":0}"#)
        let hardware = StatusCardInfoBuilder.hardware(zeroUptime)
        #expect(hardware.badge == "M2")
        #expect(hardware.rows.contains { $0.label == "已开机" && $0.value == "不足 1 分钟" })
    }

    @Test func fanBadgeUsesOnlyMeasuredPositiveRpmAgainstMaximum() throws {
        let one = try JSONDecoder().decode([PhysicalFan].self, from: Data(
            #"[{"id":0,"rpm":1500,"target_rpm":0,"min_rpm":0,"max_rpm":5000,"mode":"auto","tach_readable":true}]"#.utf8))
        let info = StatusCardInfoBuilder.fan(one)
        #expect(info.badge == "转速 30%")
        #expect(info.rows.contains { $0.label == "风扇 1" && $0.value.contains("1500 RPM") && $0.value.contains("自动") })

        let two = try JSONDecoder().decode([PhysicalFan].self, from: Data(
            #"[{"id":0,"rpm":1000,"target_rpm":0,"min_rpm":0,"max_rpm":4000,"mode":"auto","tach_readable":true},{"id":1,"rpm":3000,"target_rpm":0,"min_rpm":0,"max_rpm":4000,"mode":"manual","tach_readable":true}]"#.utf8))
        #expect(StatusCardInfoBuilder.fan(two).badge == "转速 50%")

        let zero = try JSONDecoder().decode([PhysicalFan].self, from: Data(
            #"[{"id":0,"rpm":0,"target_rpm":0,"min_rpm":0,"max_rpm":4000,"mode":"auto","tach_readable":true}]"#.utf8))
        let zeroInfo = StatusCardInfoBuilder.fan(zero)
        #expect(zeroInfo.badge == "未采集")
        #expect(zeroInfo.rows.contains { $0.label == "风扇 1" && $0.value.contains("未采集") })

        let none = StatusCardInfoBuilder.fan([])
        #expect(none.badge == "未采集")
        #expect(none.rows.contains { $0.label == "状态" && $0.value == "尚未读取到风扇读数" })
    }

    @Test func networkInterfaceClassificationKeepsUnknownNamesAsEvidence() {
        #expect(NetworkInterfaceDisplay.classify(localized: "USB LAN", type: "Ethernet", bsdName: "en8") == "以太网")
        #expect(NetworkInterfaceDisplay.classify(localized: "AirPort", type: "IEEE80211", bsdName: "en0") == "Wi-Fi")
        #expect(NetworkInterfaceDisplay.classify(localized: "Thunderbolt Bridge", type: "Bridge", bsdName: "bridge0") == "Thunderbolt Bridge")
        #expect(NetworkInterfaceDisplay.classify(localized: nil, type: "Other", bsdName: "utun1") == "utun1")
        #expect(NetworkInterfaceDisplay.classify(localized: "", type: "Other", bsdName: "") == nil)
    }
}
