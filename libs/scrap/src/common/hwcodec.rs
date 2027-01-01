use crate::{
    codec::{
        base_bitrate, codec_thread_num, enable_hwcodec_option, soft_decode_threads, EncoderApi,
        EncoderCfg, HwEncoderParams,
    },
    convert::*,
    CodecFormat, EncodeInput, ImageFormat, ImageRgb, Pixfmt, HW_STRIDE_ALIGN,
};
use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames, VideoFrame};
use hbb_common::{
    anyhow::{anyhow, bail, Context},
    bytes::Bytes,
    log,
    serde_derive::{Deserialize, Serialize},
    serde_json, ResultType,
};
use hwcodec::{
    common::{
        DataFormat, HwcodecErrno,
        Quality::{self, *},
        RateControl::{self, *},
    },
    ffmpeg::AVPixelFormat,
    ffmpeg_ram::{
        decode::{DecodeContext, DecodeFrame, Decoder},
        encode::{EncodeContext, EncodeFrame, Encoder},
        ffmpeg_linesize_offset_length, CodecInfo,
    },
};

#[cfg(all(test, windows, feature = "vram"))]
mod tests;

const DEFAULT_PIXFMT: AVPixelFormat = AVPixelFormat::AV_PIX_FMT_NV12;
pub const DEFAULT_FPS: i32 = 30;
const GOP_FPS_MULTIPLIER: i32 = 20;
const DEFAULT_GOP: i32 = DEFAULT_FPS * GOP_FPS_MULTIPLIER;
const DEFAULT_HW_QUALITY: Quality = Quality_Default;
pub const ERR_HEVC_POC: i32 = HwcodecErrno::HWCODEC_ERR_HEVC_COULD_NOT_FIND_POC as i32;

crate::generate_call_macro!(call_yuv, false);

#[cfg(not(target_os = "android"))]
lazy_static::lazy_static! {
    static ref CONFIG: std::sync::Arc<std::sync::Mutex<Option<HwCodecConfig>>> = Default::default();
    static ref CONFIG_SET_BY_IPC: std::sync::Arc<std::sync::Mutex<bool>> = Default::default();
}

#[cfg(target_os = "android")]
static MEDIACODEC_DECODE_FAILED: std::sync::atomic::AtomicU8 = std::sync::atomic::AtomicU8::new(0);

#[cfg(target_os = "android")]
fn mediacodec_decode_bit(name: &str) -> u8 {
    if name.contains("h264") {
        1
    } else if name.contains("hevc") {
        2
    } else {
        0
    }
}

/// 编码预设与码率控制枚举映射 (数值语义见 codec.rs HwEncoderParams)
pub(crate) fn map_quality(v: i32) -> Quality {
    match v {
        1..=2 => Quality_Low,
        3..=5 => Quality_Medium,
        6..=7 => Quality_High,
        _ => Quality_Default,
    }
}

pub(crate) fn map_rate_control(v: i32) -> RateControl {
    match v {
        1 => RC_CBR,
        2 => RC_VBR,
        3 => RC_CQ,
        _ => RC_DEFAULT,
    }
}

#[derive(Debug, Clone)]
pub struct HwRamEncoderConfig {
    pub name: String,
    pub mc_name: Option<String>,
    pub width: usize,
    pub height: usize,
    pub quality: f32,
    pub keyframe_interval: Option<usize>,
    pub params: Option<HwEncoderParams>,
}

pub struct HwRamEncoder {
    encoder: Encoder,
    pub format: DataFormat,
    pub pixfmt: AVPixelFormat,
    bitrate: u32, //kbs
    config: HwRamEncoderConfig,
    // 连续"已提交帧但无包产出"的计数, 见 encode_to_message 的 ENCODE_PENDING 分支。
    pending_frames: u32,
}

impl EncoderApi for HwRamEncoder {
    fn new(cfg: EncoderCfg, _i444: bool) -> ResultType<Self>
    where
        Self: Sized,
    {
        match cfg {
            EncoderCfg::HWRAM(config) => {
                let params = config.params.clone().unwrap_or_default();
                let rc = match params.rc {
                    Some(v) => map_rate_control(v),
                    None => Self::rate_control(&config),
                };
                let quality = match params.preset {
                    Some(v) => map_quality(v),
                    None => DEFAULT_HW_QUALITY,
                };
                let mut bitrate = match params.kbs {
                    Some(k) => k,
                    None => Self::bitrate(&config.name, config.width, config.height, config.quality),
                };
                bitrate = Self::check_bitrate_range(&config, bitrate);
                let fps = params.fps.unwrap_or(DEFAULT_FPS);
                let gop = params
                    .gop
                    .or_else(|| config.keyframe_interval.map(|interval| interval as i32))
                    .unwrap_or_else(|| fps.saturating_mul(GOP_FPS_MULTIPLIER));
                let ctx = EncodeContext {
                    name: config.name.clone(),
                    mc_name: config.mc_name.clone(),
                    width: config.width as _,
                    height: config.height as _,
                    pixfmt: DEFAULT_PIXFMT,
                    align: HW_STRIDE_ALIGN as _,
                    kbs: bitrate as i32,
                    fps,
                    gop,
                    quality,
                    rc,
                    q: params.q.unwrap_or(-1),
                    spatial_aq: params.spatial_aq.unwrap_or(false),
                    temporal_aq: params.temporal_aq.unwrap_or(false),
                    multipass: params.multipass.unwrap_or(0),
                    preanalysis: params.preanalysis.unwrap_or(false),
                    thread_count: codec_thread_num(16) as _, // ffmpeg's thread_count is used for cpu
                    // 厂商私有参数 (含 async_depth / low_power / low_delay_brc / cavlc):
                    // 此前 RAM 通道完全没有透传入口, 导致手动调参被 C 侧内建默认静默盖掉。
                    // 与 VRAM 通道共用 codec.rs::hw_vendor_opts 一份构造逻辑。
                    opts: crate::codec::hw_vendor_opts(&params),
                };
                let format = match Encoder::format_from_name(config.name.clone()) {
                    Ok(format) => format,
                    Err(_) => {
                        return Err(anyhow!(format!(
                            "failed to get format from name:{}",
                            config.name
                        )))
                    }
                };
                match Encoder::new(ctx.clone()) {
                    Ok(encoder) => Ok(HwRamEncoder {
                        encoder,
                        format,
                        pixfmt: ctx.pixfmt,
                        bitrate,
                        config,
                        pending_frames: 0,
                    }),
                    Err(_) => Err(anyhow!(format!("Failed to create encoder"))),
                }
            }
            _ => Err(anyhow!("encoder type mismatch")),
        }
    }

    fn encode_to_message(&mut self, input: EncodeInput, ms: i64) -> ResultType<VideoFrame> {
        // 连续无产出帧数上限: 超过它说明编码器真的不干活 (硬件被独占 / 驱动异常),
        // 而不是异步流水线还没吐出第一个包。30 帧约等于 1 秒 (30fps)。
        const MAX_PENDING_FRAMES: u32 = 30;
        let mut vf = VideoFrame::new();
        let mut frames = Vec::new();
        for frame in self
            .encode(input.yuv()?, ms)
            .with_context(|| "Failed to encode")?
        {
            frames.push(EncodedVideoFrame {
                data: Bytes::from(frame.data),
                pts: frame.pts,
                key: frame.key == 1,
                ..Default::default()
            });
        }
        if frames.len() > 0 {
            self.pending_frames = 0;
            let frames = EncodedVideoFrames {
                frames: frames.into(),
                ..Default::default()
            };
            match self.format {
                DataFormat::H264 => vf.set_h264s(frames),
                DataFormat::H265 => vf.set_h265s(frames),
                _ => bail!("unsupported format: {:?}", self.format),
            }
            Ok(vf)
        } else {
            // 硬件编码器的异步流水线 (async_depth >= 1) 在启动、关键帧切换后的前几帧
            // 本就不产出包, 这是正常行为而非编码失败。原来这里报 "no valid frame",
            // 调用方 (video_service.rs handle_one_frame) 会把它计入失败, 且首帧失败
            // 对非 latency_free 编码器直接 disable() → 清空 ram_encode → 整机降级为
            // 软件编码 (AV1)。改为返回 ENCODE_PENDING, 调用方直接跳过 (与 vram 路径
            // vram.rs 的 ENCODE_PENDING 对齐)。
            self.pending_frames += 1;
            if self.pending_frames > MAX_PENDING_FRAMES {
                log::error!(
                    "{} produced no frame for {} consecutive frames, switch encoder",
                    self.config.name,
                    self.pending_frames
                );
                self.pending_frames = 0;
                bail!(crate::codec::ENCODE_NEED_SWITCH);
            }
            bail!(crate::codec::ENCODE_PENDING)
        }
    }

    fn yuvfmt(&self) -> crate::EncodeYuvFormat {
        let pixfmt = if self.pixfmt == AVPixelFormat::AV_PIX_FMT_NV12 {
            Pixfmt::NV12
        } else {
            Pixfmt::I420
        };
        let stride = self
            .encoder
            .linesize
            .clone()
            .drain(..)
            .map(|i| i as usize)
            .collect();
        crate::EncodeYuvFormat {
            pixfmt,
            w: self.encoder.ctx.width as _,
            h: self.encoder.ctx.height as _,
            stride,
            u: self.encoder.offset[0] as _,
            v: if pixfmt == Pixfmt::NV12 {
                0
            } else {
                self.encoder.offset[1] as _
            },
        }
    }

    #[cfg(feature = "vram")]
    fn input_texture(&self) -> bool {
        false
    }

    fn set_quality(&mut self, ratio: f32) -> ResultType<()> {
        let mut bitrate = Self::bitrate(
            &self.config.name,
            self.config.width,
            self.config.height,
            ratio,
        );
        if bitrate > 0 {
            bitrate = Self::check_bitrate_range(&self.config, bitrate);
            self.encoder.set_bitrate(bitrate as _).ok();
            self.bitrate = bitrate;
        }
        self.config.quality = ratio;
        Ok(())
    }

    fn force_keyframe(&mut self) -> ResultType<()> {
        self.encoder
            .set_force_keyframe()
            .map_err(|_| anyhow!("set_force_keyframe failed"))
    }

    fn bitrate(&self) -> u32 {
        self.bitrate
    }

    fn support_changing_quality(&self) -> bool {
        ["vaapi"].iter().all(|&x| !self.config.name.contains(x))
    }

    fn latency_free(&self) -> bool {
        ["mediacodec", "videotoolbox"]
            .iter()
            .all(|&x| !self.config.name.contains(x))
    }

    fn is_hardware(&self) -> bool {
        true
    }

    fn disable(&self) {
        HwCodecConfig::clear(false, true);
    }
}

impl HwRamEncoder {
    pub fn try_get(format: CodecFormat) -> Option<CodecInfo> {
        let mut info = None;
        let best = CodecInfo::prioritized(HwCodecConfig::get().ram_encode);
        match format {
            CodecFormat::H264 => {
                if let Some(v) = best.h264 {
                    info = Some(v);
                }
            }
            CodecFormat::H265 => {
                if let Some(v) = best.h265 {
                    info = Some(v);
                }
            }
            _ => {}
        }
        info
    }

    pub fn encode(&mut self, yuv: &[u8], ms: i64) -> ResultType<Vec<EncodeFrame>> {
        match self.encoder.encode(yuv, ms) {
            Ok(v) => {
                let mut data = Vec::<EncodeFrame>::new();
                data.append(v);
                Ok(data)
            }
            Err(code) => Err(anyhow!("RAM encode failed: {}", code)),
        }
    }

    fn rate_control(_config: &HwRamEncoderConfig) -> RateControl {
        #[cfg(target_os = "android")]
        if _config.name.contains("mediacodec") {
            return RC_VBR;
        }
        RC_CBR
    }

    pub fn bitrate(name: &str, width: usize, height: usize, ratio: f32) -> u32 {
        Self::calc_bitrate(width, height, ratio, name.contains("h264"))
    }

    pub fn calc_bitrate(width: usize, height: usize, ratio: f32, h264: bool) -> u32 {
        let base = base_bitrate(width as _, height as _) as f32 * ratio;
        let threshold = 2000.0;
        let decay_rate = 0.001; // 1000 * 0.001 = 1
        let factor: f32 = if cfg!(target_os = "android") {
            // https://stackoverflow.com/questions/26110337/what-are-valid-bit-rates-to-set-for-mediacodec?rq=3
            if base > threshold {
                1.0 + 4.0 / (1.0 + (base - threshold) * decay_rate)
            } else {
                5.0
            }
        } else if h264 {
            if base > threshold {
                1.0 + 1.0 / (1.0 + (base - threshold) * decay_rate)
            } else {
                2.0
            }
        } else {
            if base > threshold {
                1.0 + 0.5 / (1.0 + (base - threshold) * decay_rate)
            } else {
                1.5
            }
        };
        (base * factor) as u32
    }

    pub fn check_bitrate_range(_config: &HwRamEncoderConfig, bitrate: u32) -> u32 {
        #[cfg(target_os = "android")]
        if _config.name.contains("mediacodec") {
            let info = crate::android::ffi::get_codec_info();
            if let Some(info) = info {
                if let Some(codec) = info
                    .codecs
                    .iter()
                    .find(|c| Some(c.name.clone()) == _config.mc_name && c.is_encoder)
                {
                    if codec.max_bitrate > codec.min_bitrate {
                        if bitrate > codec.max_bitrate {
                            return codec.max_bitrate;
                        }
                        if bitrate < codec.min_bitrate {
                            return codec.min_bitrate;
                        }
                    }
                }
            }
        }
        bitrate
    }
}

pub struct HwRamDecoder {
    decoder: Decoder,
    pub info: CodecInfo,
}

impl HwRamDecoder {
    fn soft_info(format: CodecFormat) -> Option<CodecInfo> {
        let soft = CodecInfo::soft();
        match format {
            CodecFormat::H264 => soft.h264,
            CodecFormat::H265 => soft.h265,
            _ => None,
        }
    }

    pub fn try_get(format: CodecFormat) -> Option<CodecInfo> {
        let mut info = Self::soft_info(format);
        if enable_hwcodec_option() {
            let best = CodecInfo::prioritized(HwCodecConfig::get().ram_decode);
            match format {
                CodecFormat::H264 => {
                    if let Some(v) = best.h264 {
                        info = Some(v);
                    }
                }
                CodecFormat::H265 => {
                    if let Some(v) = best.h265 {
                        info = Some(v);
                    }
                }
                _ => {}
            }
        }
        info
    }

    pub fn new(format: CodecFormat) -> ResultType<Self> {
        let info = HwRamDecoder::try_get(format);
        log::info!("try create {info:?} ram decoder");
        let Some(info) = info else {
            bail!("unsupported format: {:?}", format);
        };
        match Self::create(&info) {
            Ok(decoder) => Ok(HwRamDecoder { decoder, info }),
            Err(_) => {
                log::error!("create {} ram decoder failed", info.name);
                #[cfg(target_os = "android")]
                {
                    if info.name.contains("mediacodec") {
                        MEDIACODEC_DECODE_FAILED.fetch_or(
                            mediacodec_decode_bit(&info.name),
                            std::sync::atomic::Ordering::SeqCst,
                        );
                        if let Some(soft) = Self::soft_info(format) {
                            if let Ok(decoder) = Self::create(&soft) {
                                return Ok(HwRamDecoder { decoder, info: soft });
                            }
                        }
                    }
                }
                HwCodecConfig::clear(false, false);
                Err(anyhow!(format!("Failed to create decoder")))
            }
        }
    }

    /// 软解 (libx264/libx265): priority=Soft (见 hwcodec `CodecInfo::soft()`)。
    /// 名字再挡一道 mediacodec/videotoolbox —— 它们的 hwdevice 也是 NONE
    /// (ffmpeg 的 mediacodec wrapper 不走 hwcontext), 但它们是硬解, 线程由
    /// 框架自管, 不能按软解对待。
    fn is_soft(info: &CodecInfo) -> bool {
        info.priority == hwcodec::ffmpeg_ram::Priority::Soft as i32
            && !info.name.contains("mediacodec")
            && !info.name.contains("videotoolbox")
    }

    fn create(info: &CodecInfo) -> Result<Decoder, ()> {
        Decoder::new(DecodeContext {
            name: info.name.clone(),
            device_type: info.hwdevice.clone(),
            // 软解: 物理核心数, 不做动态/内存钳制 (见 soft_decode_threads)。
            // 硬解: D3D11VA 由 hwcodec C 侧强制 thread_count=1 (GPU 异步,
            // ffmpeg 线程只提交包/取帧); mediacodec 的 thread_count 被
            // ffmpeg wrapper 忽略 (线程由 Android MediaCodec 框架自管)。
            thread_count: if Self::is_soft(info) {
                soft_decode_threads()
            } else {
                1
            },
        })
    }

    #[cfg(target_os = "android")]
    fn soft_info_of(format: DataFormat) -> Option<CodecInfo> {
        let soft = CodecInfo::soft();
        match format {
            DataFormat::H264 => soft.h264,
            DataFormat::H265 => soft.h265,
            _ => None,
        }
    }

    /// mediacodec 解码失败时就地换成软解并重放当前包。
    ///
    /// 必须在这里兜住: mediacodec 走延迟 open (extradata 只能从码流首包取, 见
    /// hwcodec cpp/common/annexb.h), 所以创建成功不代表本机真能出帧。失败若冒到
    /// client.rs, 首帧失败会把整个 H264 标为不支持并上报服务端
    /// (src/client.rs:2983), 影响面远大于回退软解。
    ///
    /// 只在软解能独立解出这一包时才换 —— 那说明该包是 IDR, 软解已被正确初始化。
    #[cfg(target_os = "android")]
    fn fallback_to_soft(&mut self, data: &[u8]) -> bool {
        if !self.info.name.contains("mediacodec") {
            return false;
        }
        let Some(soft) = Self::soft_info_of(self.info.format) else {
            return false;
        };
        let Ok(mut decoder) = Self::create(&soft) else {
            return false;
        };
        if decoder.decode(data).is_err() {
            return false;
        }
        MEDIACODEC_DECODE_FAILED.fetch_or(
            mediacodec_decode_bit(&self.info.name),
            std::sync::atomic::Ordering::SeqCst,
        );
        log::warn!(
            "{} decode failed, fallback to {}",
            self.info.name,
            soft.name
        );
        self.decoder = decoder;
        self.info = soft;
        true
    }

    pub fn decode<'a>(&'a mut self, data: &[u8]) -> ResultType<Vec<HwRamDecoderImage<'a>>> {
        // 先把 Result 收敛成 Option<i32>, 否则 if let 的临时值会把 self 的可变
        // 借用带到分支体里, 与下面的 fallback_to_soft(&mut self) 冲突。
        let err = match self.decoder.decode(data) {
            Ok(_) => None,
            Err(e) => Some(e),
        };
        if let Some(e) = err {
            #[cfg(target_os = "android")]
            {
                if self.fallback_to_soft(data) {
                    // 已换成软解并重放过当前包, 走下面的 frames() 取帧
                } else {
                    // 软解也解不出当前包 —— 多数是当前包非 IDR, 软解需要关键帧
                    // 才能起。这不等于码流损坏, 返回 Ok(空) 让上层继续等下一个包
                    // (下次 decode 仍会重试 fallback, 直到碰到 IDR)。否则 client.rs
                    // 的 fail_counter 会在 3 次连续 Err 后把 H264 标为不支持, 服务端
                    // 退到 AV1 软编 —— 比多等几个包糟糕得多。
                    log::warn!(
                        "{}, fallback to soft pending (wait for key frame)",
                        e.to_string()
                    );
                    return Ok(vec![]);
                }
            }
            #[cfg(not(target_os = "android"))]
            {
                return Err(anyhow!(e));
            }
        }
        Ok(self
            .decoder
            .frames()
            .iter()
            .map(|f| HwRamDecoderImage { frame: f })
            .collect())
    }
}

pub struct HwRamDecoderImage<'a> {
    frame: &'a DecodeFrame,
}

impl HwRamDecoderImage<'_> {
    // rgb [in/out] fmt and stride must be set in ImageRgb
    pub fn to_fmt(&self, rgb: &mut ImageRgb, i420: &mut Vec<u8>) -> ResultType<()> {
        let frame = self.frame;
        let width = frame.width;
        let height = frame.height;
        rgb.w = width as _;
        rgb.h = height as _;
        let dst_align = rgb.align();
        let bytes_per_row = (rgb.w * 4 + dst_align - 1) & !(dst_align - 1);
        rgb.raw.resize(rgb.h * bytes_per_row, 0);
        match frame.pixfmt {
            AVPixelFormat::AV_PIX_FMT_NV12 => {
                // I420ToARGB is much faster than NV12ToARGB in tests on Windows
                if cfg!(windows) {
                    let Ok((linesize_i420, offset_i420, len_i420)) = ffmpeg_linesize_offset_length(
                        AVPixelFormat::AV_PIX_FMT_YUV420P,
                        width as _,
                        height as _,
                        HW_STRIDE_ALIGN,
                    ) else {
                        bail!("failed to get i420 linesize, offset, length");
                    };
                    i420.resize(len_i420 as _, 0);
                    let i420_offset_y = unsafe { i420.as_ptr().add(0) as _ };
                    let i420_offset_u = unsafe { i420.as_ptr().add(offset_i420[0] as _) as _ };
                    let i420_offset_v = unsafe { i420.as_ptr().add(offset_i420[1] as _) as _ };
                    call_yuv!(NV12ToI420(
                        frame.data[0].as_ptr(),
                        frame.linesize[0],
                        frame.data[1].as_ptr(),
                        frame.linesize[1],
                        i420_offset_y,
                        linesize_i420[0],
                        i420_offset_u,
                        linesize_i420[1],
                        i420_offset_v,
                        linesize_i420[2],
                        width,
                        height,
                    ));
                    let f = match rgb.fmt() {
                        ImageFormat::ARGB => I420ToARGB,
                        ImageFormat::ABGR => I420ToABGR,
                        _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                    };
                    call_yuv!(f(
                        i420_offset_y,
                        linesize_i420[0],
                        i420_offset_u,
                        linesize_i420[1],
                        i420_offset_v,
                        linesize_i420[2],
                        rgb.raw.as_mut_ptr(),
                        bytes_per_row as _,
                        width,
                        height,
                    ));
                } else {
                    let f = match rgb.fmt() {
                        ImageFormat::ARGB => NV12ToARGB,
                        ImageFormat::ABGR => NV12ToABGR,
                        _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                    };
                    call_yuv!(f(
                        frame.data[0].as_ptr(),
                        frame.linesize[0],
                        frame.data[1].as_ptr(),
                        frame.linesize[1],
                        rgb.raw.as_mut_ptr(),
                        bytes_per_row as _,
                        width,
                        height,
                    ));
                }
            }
            AVPixelFormat::AV_PIX_FMT_YUV420P => {
                let f = match rgb.fmt() {
                    ImageFormat::ARGB => I420ToARGB,
                    ImageFormat::ABGR => I420ToABGR,
                    _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                };
                call_yuv!(f(
                    frame.data[0].as_ptr(),
                    frame.linesize[0],
                    frame.data[1].as_ptr(),
                    frame.linesize[1],
                    frame.data[2].as_ptr(),
                    frame.linesize[2],
                    rgb.raw.as_mut_ptr(),
                    bytes_per_row as _,
                    width,
                    height,
                ));
            }
        }
        Ok(())
    }
}

#[cfg(target_os = "android")]
fn get_mime_type(codec: DataFormat) -> &'static str {
    match codec {
        DataFormat::VP8 => "video/x-vnd.on2.vp8",
        DataFormat::VP9 => "video/x-vnd.on2.vp9",
        DataFormat::AV1 => "video/av01",
        DataFormat::H264 => "video/avc",
        DataFormat::H265 => "video/hevc",
    }
}

#[derive(Debug, Default, Serialize, Deserialize, Clone)]
pub struct HwCodecConfig {
    #[serde(default)]
    pub signature: u64,
    #[serde(default)]
    pub ram_encode: Vec<CodecInfo>,
    #[serde(default)]
    pub ram_decode: Vec<CodecInfo>,
    #[cfg(feature = "vram")]
    #[serde(default)]
    pub vram_encode: Vec<hwcodec::vram::FeatureContext>,
    #[cfg(feature = "vram")]
    #[serde(default)]
    pub vram_decode: Vec<hwcodec::vram::DecodeContext>,
}

// HwCodecConfig2 is used to store the config in json format,
// confy can't serde HwCodecConfig successfully if the non-first struct Vec is empty due to old toml version.
// struct T { a: Vec<A>, b: Vec<String>} will fail if b is empty, but struct T { a: Vec<String>, b: Vec<String>} is ok.
#[derive(Debug, Default, Serialize, Deserialize, Clone)]
struct HwCodecConfig2 {
    #[serde(default)]
    pub config: String,
}

// ipc server process start check process once, other process get from ipc server once
// install: --server start check process, check process send to --server,  ui get from --server
// portable: ui start check process, check process send to ui
// sciter and unilink: get from ipc server
impl HwCodecConfig {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn set(config: String) {
        let config = serde_json::from_str(&config).unwrap_or_default();
        log::info!("set hwcodec config");
        log::debug!("{config:?}");
        #[cfg(any(windows, target_os = "macos"))]
        hbb_common::config::common_store(
            &HwCodecConfig2 {
                config: serde_json::to_string_pretty(&config).unwrap_or_default(),
            },
            "_hwcodec",
        );
        *CONFIG.lock().unwrap() = Some(config);
        *CONFIG_SET_BY_IPC.lock().unwrap() = true;
    }

    pub fn get() -> HwCodecConfig {
        #[cfg(target_os = "android")]
        {
            let info = crate::android::ffi::get_codec_info();
            log::info!("all codec info: {info:?}");
            struct T {
                name_prefix: &'static str,
                data_format: DataFormat,
            }
            let ts = vec![
                T {
                    name_prefix: "h264",
                    data_format: DataFormat::H264,
                },
                T {
                    name_prefix: "hevc",
                    data_format: DataFormat::H265,
                },
            ];
            let mut e = vec![];
            if let Some(info) = info {
                ts.iter().for_each(|t| {
                    let codecs: Vec<_> = info
                        .codecs
                        .iter()
                        .filter(|c| {
                            c.is_encoder
                                && c.mime_type.as_str() == get_mime_type(t.data_format)
                                && c.nv12
                                && c.hw == Some(true) //only use hardware codec
                        })
                        .collect();
                    let screen_wh = std::cmp::max(info.w, info.h);
                    let mut best = None;
                    if let Some(codec) = codecs
                        .iter()
                        .find(|c| c.max_width >= screen_wh && c.max_height >= screen_wh)
                    {
                        best = Some(codec.name.clone());
                    } else {
                        // find the max resolution
                        let mut max_area = 0;
                        for codec in codecs.iter() {
                            if codec.max_width * codec.max_height > max_area {
                                best = Some(codec.name.clone());
                                max_area = codec.max_width * codec.max_height;
                            }
                        }
                    }
                    if let Some(best) = best {
                        e.push(CodecInfo {
                            name: format!("{}_mediacodec", t.name_prefix),
                            mc_name: Some(best),
                            format: t.data_format,
                            hwdevice: hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
                            priority: 0,
                        });
                    }
                });
            }
            log::debug!("e: {e:?}");
            let failed = MEDIACODEC_DECODE_FAILED.load(std::sync::atomic::Ordering::SeqCst);
            let mut d: Vec<CodecInfo> = vec![];
            ts.iter().for_each(|t| {
                if (failed & mediacodec_decode_bit(t.name_prefix)) == 0 {
                    d.push(CodecInfo {
                        name: format!("{}_mediacodec", t.name_prefix),
                        mc_name: None,
                        format: t.data_format,
                        hwdevice: hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
                        priority: hwcodec::ffmpeg_ram::Priority::Best as _,
                    });
                }
            });
            log::debug!("d: {d:?}");
            HwCodecConfig {
                ram_encode: e,
                ram_decode: d,
                ..Default::default()
            }
        }
        #[cfg(any(windows, target_os = "macos"))]
        {
            let config = CONFIG.lock().unwrap().clone();
            match config {
                Some(c) => c,
                None => {
                    log::info!("try load cached hwcodec config");
                    let c = hbb_common::config::common_load::<HwCodecConfig2>("_hwcodec");
                    let c: HwCodecConfig = serde_json::from_str(&c.config).unwrap_or_default();
                    let new_signature = hwcodec::common::get_gpu_signature();
                    if c.signature == new_signature {
                        log::debug!("load cached hwcodec config: {c:?}");
                        *CONFIG.lock().unwrap() = Some(c.clone());
                        c
                    } else {
                        log::info!(
                            "gpu signature changed, {} -> {}",
                            c.signature,
                            new_signature
                        );
                        HwCodecConfig::default()
                    }
                }
            }
        }
        #[cfg(target_os = "linux")]
        {
            CONFIG.lock().unwrap().clone().unwrap_or_default()
        }
        #[cfg(target_os = "ios")]
        {
            HwCodecConfig::default()
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn get_set_value() -> Option<HwCodecConfig> {
        let set = CONFIG_SET_BY_IPC.lock().unwrap().clone();
        if set {
            CONFIG.lock().unwrap().clone()
        } else {
            None
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn already_set() -> bool {
        CONFIG_SET_BY_IPC.lock().unwrap().clone()
    }

    pub fn clear(vram: bool, encode: bool) {
        log::info!("clear hwcodec config, vram: {vram}, encode: {encode}");
        #[cfg(target_os = "android")]
        crate::android::ffi::clear_codec_info();
        #[cfg(not(target_os = "android"))]
        {
            let mut c = CONFIG.lock().unwrap();
            if let Some(c) = c.as_mut() {
                if vram {
                    #[cfg(feature = "vram")]
                    if encode {
                        c.vram_encode = vec![];
                    } else {
                        c.vram_decode = vec![];
                    }
                } else {
                    if encode {
                        c.ram_encode = vec![];
                    } else {
                        c.ram_decode = vec![];
                    }
                }
            }
        }
        crate::codec::Encoder::update(crate::codec::EncodingUpdate::Check);
    }
}

pub fn check_available_hwcodec() -> String {
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    hwcodec::common::setup_parent_death_signal();
    let ctx = EncodeContext {
        name: String::from(""),
        mc_name: None,
        width: 1280,
        height: 720,
        pixfmt: DEFAULT_PIXFMT,
        align: HW_STRIDE_ALIGN as _,
        kbs: 1000,
        fps: DEFAULT_FPS,
        gop: DEFAULT_GOP,
        quality: DEFAULT_HW_QUALITY,
        rc: RC_CBR,
        q: -1,
        spatial_aq: false,
        temporal_aq: false,
        multipass: 0,
        preanalysis: false,
        thread_count: 4,
        // 能力探测阶段不带任何 profile 参数 (用编码器默认能力判定可用性)
        opts: String::new(),
    };
    #[cfg(feature = "vram")]
    let vram = crate::vram::check_available_vram();
    #[cfg(feature = "vram")]
    let vram_string = vram.2;
    #[cfg(not(feature = "vram"))]
    let vram_string = "".to_owned();
    let c = HwCodecConfig {
        ram_encode: Encoder::available_encoders(ctx, Some(vram_string)),
        ram_decode: Decoder::available_decoders(),
        #[cfg(feature = "vram")]
        vram_encode: vram.0,
        #[cfg(feature = "vram")]
        vram_decode: vram.1,
        signature: hwcodec::common::get_gpu_signature(),
    };
    log::debug!("{c:?}");
    serde_json::to_string(&c).unwrap_or_default()
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn start_check_process() {
    if !enable_hwcodec_option() || HwCodecConfig::already_set() {
        return;
    }
    use std::sync::Once;
    let f = || {
        if let Ok(exe) = std::env::current_exe() {
            if let Some(_) = exe.file_name().to_owned() {
                let arg = "--check-hwcodec-config";
                let mut cmd = std::process::Command::new(exe);
                cmd.arg(arg).env("HWCODEC_ASYNC_DEPTH", "1");
                if let Ok(mut child) = cmd.spawn() {
                    #[cfg(windows)]
                    hwcodec::common::child_exit_when_parent_exit(child.id());
                    // 等待探测结束。冷启动的机器上可能要 1-2 分钟: 装了多个显示适配器
                    // (尤其是虚拟显示驱动) 时, 每个适配器都要实建一次编码器, vram/ram 的
                    // 编解码再全测一遍。原来只等 30 秒且超时即 kill 子进程 —— 子进程被杀
                    // 之后探测结果永远送不到 server, server 只能沿用旧缓存, 而缓存里的
                    // vram_encode.luid 会随重启失效 → vram 编码不可用 → 回退 RAM 路径 →
                    // 再被首帧空产出打回软件编码。
                    // 这里放宽到 180 秒, 且超时后不再强杀 (子进程已加入 job object, 父进程
                    // 退出时会一并回收), 由下面的 wait() 兜底, 保证结果送达。
                    for _ in 0..180 {
                        std::thread::sleep(std::time::Duration::from_secs(1));
                        if let Ok(Some(_)) = child.try_wait() {
                            break;
                        }
                    }
                    if child.try_wait().ok().flatten().is_none() {
                        log::warn!(
                            "Check hwcodec config still running after 180s, keep waiting for its result"
                        );
                    }
                    std::thread::sleep(std::time::Duration::from_millis(30));
                    match child.try_wait() {
                        Ok(Some(status)) => {
                            log::info!("Check hwcodec config, exit with: {status}")
                        }
                        Ok(None) => {
                            log::info!(
                                "Check hwcodec config, status not ready yet, let's really wait"
                            );
                            let res = child.wait();
                            log::info!("Check hwcodec config, wait result: {res:?}");
                        }
                        Err(e) => {
                            log::error!("Check hwcodec config, error attempting to wait: {e}")
                        }
                    }
                }
            }
        };
    };
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        std::thread::spawn(f);
    });
}
