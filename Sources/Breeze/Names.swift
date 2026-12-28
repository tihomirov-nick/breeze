import BreezeCore
import BreezeHelperCore
import Foundation

/// The words for what Breeze works with.
enum Names {
    static func sensor(_ id: String) -> String {
        switch id {
        case Sensor.cpu: return L("CPU, среднее по ядрам")
        case Sensor.cpuHottest: return L("CPU, самое горячее ядро")
        case Sensor.gpu: return L("GPU, среднее")
        case Sensor.gpuHottest: return L("GPU, самая горячая точка")
        case Sensor.ssd: return "SSD"
        case Sensor.battery: return L("Батарея")
        case Sensor.wifi: return "Wi-Fi"
        case Sensor.palmRest: return L("Подставка для рук")
        default:
            guard let info = info(id) else { return id }
            return info.title == info.code ? "\(info.part.title), \(info.code)" : "\(info.part.title): \(info.title)"
        }
    }

    /// A single sensor from its id: `smc:KEY` or `hid:Name` (`hid:Name#n`).
    static func info(_ id: String) -> SensorInfo? {
        if let key = Sensor.rawKey(id) { return SensorInfo.smc(key) }
        guard id.hasPrefix("hid:") else { return nil }
        let rest = id.dropFirst(4)
        let parts = rest.split(separator: "#", maxSplits: 1)
        return SensorInfo.hid(String(parts[0]), occurrence: parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
    }

    /// A short name for the panel.
    static func sensorShort(_ id: String) -> String {
        switch id {
        case Sensor.cpu: return "CPU"
        case Sensor.cpuHottest: return L("CPU, пик")
        case Sensor.gpu: return "GPU"
        case Sensor.gpuHottest: return L("GPU, пик")
        case Sensor.palmRest: return L("Подставка")
        default: return sensor(id)
        }
    }

    static func fan(_ index: Int) -> String {
        switch index {
        case 0: return L("Левый")
        case 1: return L("Правый")
        default: return L("Вентилятор %@", "\(index + 1)")
        }
    }

    static func fanLong(_ index: Int) -> String {
        switch index {
        case 0: return L("Левый вентилятор")
        case 1: return L("Правый вентилятор")
        default: return L("Вентилятор %@", "\(index + 1)")
        }
    }

    static func mode(_ mode: FanSetting.Mode) -> String {
        switch mode {
        case .system: return L("Система")
        case .fixed: return L("Постоянные обороты")
        case .sensor: return L("По датчику")
        }
    }

    static func rpm(_ value: Double) -> String {
        L("%@ об/мин", "\(Int(value.rounded()))")
    }

    static func temperature(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }

    /// «20 %» in Russian, "20%" in English.
    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))" + (Localization.current == "ru" ? " %" : "%")
    }

    static func conditionKind(_ kind: Condition.Kind) -> String {
        switch kind {
        case .temperatureAbove: return L("Температура выше")
        case .temperatureBelow: return L("Температура ниже")
        case .onPower: return L("Питание от сети")
        case .onBattery: return L("Питание от батареи")
        case .batteryBelow: return L("Заряд батареи не выше")
        case .appRunning: return L("Запущено приложение")
        }
    }

    static func condition(_ condition: Condition) -> String {
        switch condition {
        case .temperatureAbove(let sensor, let celsius):
            return L("%@ выше %@", sensorShort(sensor), temperature(celsius))
        case .temperatureBelow(let sensor, let celsius):
            return L("%@ ниже %@", sensorShort(sensor), temperature(celsius))
        case .onPower:
            return L("Питание от сети")
        case .onBattery:
            return L("Питание от батареи")
        case .batteryBelow(let percent):
            return L("Заряд не выше %@", self.percent(Double(percent)))
        case .appRunning(_, let name):
            return L("Запущено «%@»", name)
        }
    }
}
