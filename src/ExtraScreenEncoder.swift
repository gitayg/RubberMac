import CoreMedia
import Foundation
import VideoToolbox

// H.264 as a plain byte stream, with no frame held back.
final class ExtraScreenEncoder {
    private var session: VTCompressionSession!
    private let output: (Data) -> Void
    private static let startCode = Data([0, 0, 0, 1])
    // Sent after each frame: it tells the player the frame is complete, so it doesn't wait for the next one to show it.
    private static let endOfFrame = Data([0, 0, 0, 1, 0x09, 0xF0])

    init(width: Int, height: Int, megabits: Int, output: @escaping (Data) -> Void) throws {
        self.output = output
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: spec,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else { throw ExtraScreenError(message: "This Mac has no video encoder to spare (\(status)).") }
        session = made
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: megabits * 1_000_000,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 600,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in properties {
            let result = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            if result != noErr { log("extra screen: the encoder ignored \(key) (\(result))") }
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    func encode(_ image: CVImageBuffer, whole: Bool = false) {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid,
                                        frameProperties: whole ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { [output] status, _, sample in
            guard status == noErr, let sample, let bytes = Self.byteStream(sample) else { return output(Data()) }
            output(bytes)
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time)
    }

    private static func byteStream(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let format = CMSampleBufferGetFormatDescription(sample)
        else { return nil }
        var data = Data()
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                    parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil) == noErr, let pointer {
                    data += startCode
                    data.append(pointer, count: size)
                }
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var raw = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &raw) == noErr else { return nil }
        var offset = 0
        while offset + 4 <= length {
            let size = raw[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            offset += 4
            data += startCode
            data.append(contentsOf: raw[offset..<min(offset + size, length)])
            offset += size
        }
        return data + endOfFrame
    }
}
