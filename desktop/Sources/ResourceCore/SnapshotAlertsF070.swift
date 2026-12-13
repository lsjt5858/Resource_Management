public struct SnapshotAlertsF070: Sendable {
    public struct Accessory: Sendable {
        public let name: String
        public let readings: [BluetoothAccessory.Reading]
    }

    public let rootRemainingBytes: UInt64?
    public let accessories: [Accessory]

    public init(snapshot: Snapshot?) {
        let roots = snapshot?.disks?.filter { $0.mount == "/" } ?? []
        if roots.count == 1, let root = roots.first, root.total > 0, root.used <= root.total {
            let remaining = root.total - root.used
            // 10 * remaining < total, expressed without overflowing the product.
            rootRemainingBytes = remaining < 30_000_000_000 && remaining <= (root.total - 1) / 10
                ? remaining : nil
        } else {
            rootRemainingBytes = nil
        }
        accessories = (snapshot?.bluetooth ?? []).compactMap { accessory in
            guard accessory.connected == true, let readings = accessory.battery else { return nil }
            let low = readings.filter { $0.percent < 20 }
            return low.isEmpty ? nil : Accessory(name: accessory.name, readings: low)
        }
    }
}
