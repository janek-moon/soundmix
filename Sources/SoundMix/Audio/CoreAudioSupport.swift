// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import CoreAudio
import Foundation

enum CoreAudioError: Error {
    case osStatus(OSStatus)
    case missingValue
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    func readScalar<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector,
        default defaultValue: T
    ) throws -> T {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        guard status == noErr else { throw CoreAudioError.osStatus(status) }
        return value
    }

    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { throw CoreAudioError.osStatus(status) }
        return value.takeRetainedValue() as String
    }

    func readObjectIDList(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var address = Self.address(selector)
        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size)
        guard sizeStatus == noErr else { throw CoreAudioError.osStatus(sizeStatus) }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &ids)
        guard status == noErr else { throw CoreAudioError.osStatus(status) }
        return ids
    }
}

extension AudioObjectID {
    static func defaultOutputDevice() throws -> AudioObjectID {
        try system.readScalar(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0))
    }

    static func audioProcessList() throws -> [AudioObjectID] {
        try system.readObjectIDList(kAudioHardwarePropertyProcessObjectList)
    }

    static func allDevices() throws -> [AudioObjectID] {
        try system.readObjectIDList(kAudioHardwarePropertyDevices)
    }

    var processBundleID: String? {
        try? readString(kAudioProcessPropertyBundleID)
    }

    var isRunningAudioOutput: Bool {
        ((try? readScalar(kAudioProcessPropertyIsRunningOutput, default: UInt32(0))) ?? 0) != 0
    }

    var name: String? {
        try? readString(kAudioObjectPropertyName)
    }

    /// Number of output channels the device presents, summed across its output
    /// streams. Falls back to 2 when the configuration cannot be read.
    func outputChannelCount() -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size > 0 else {
            return 2
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, raw) == noErr else { return 2 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var channels = 0
        for buffer in list { channels += Int(buffer.mNumberChannels) }
        return channels
    }
}
