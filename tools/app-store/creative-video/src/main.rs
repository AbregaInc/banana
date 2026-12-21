#[cfg(all(
    not(test),
    feature = "dynamic-linking",
    any(target_os = "macos", target_os = "linux"), not(target_feature = "crt-static"),
))]
use fframes_dylib as _;
use banana_email_banner::{
    BananaEmailBannerMedia, HEADER_HEIGHT, HEADER_WIDTH, HeaderBannerVideo, SEARCH_HEIGHT,
    SEARCH_WIDTH, SearchBannerVideo,
};
use fframes::cli::clap;
use fframes::{EncoderOptions, RenderOptions, StaticMediaProvider, Video, cli};
use fframes_skia_renderer::{
    SkiaFFramesRenderer, SkiaPipelineConcurrencyPolicy, SkiaPipelineConfig,
    metal::SkiaMetalCtx,
};
use std::process::ExitCode;

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
enum BannerFormat {
    Header,
    Search,
}

#[derive(Debug, clap::Args)]
struct VideoArgs {
    #[arg(long, value_enum, default_value_t = BannerFormat::Header, global = true)]
    format: BannerFormat,
}

fn run_video<V: Video + Send + Sync + std::fmt::Debug>(
    video: &V,
    media: &BananaEmailBannerMedia,
    args: cli::Cli<VideoArgs>,
    width: usize,
    height: usize,
) -> ExitCode {
    let gpu = SkiaMetalCtx::new(width, height).expect("GPU context");
    cli::new(
        video,
        RenderOptions {
            media: Some(media),
            video_encoder_options: EncoderOptions {
                preferred_encoder: Some("libx264"),
                codec_params: Some(&[
                    ("crf", "17"),
                    ("preset", "medium"),
                    ("tune", "animation"),
                ]),
                ..Default::default()
            },
            ..Default::default()
        },
    )
    .args(args)
    .backend(
        SkiaFFramesRenderer::new_metal(
            &gpu,
            SkiaPipelineConfig {
                concurrency_policy: SkiaPipelineConcurrencyPolicy::MaxPerformance,
                ..Default::default()
            },
        )
        .expect("skia renderer"),
    )
    .preview(fframes_native_player::cli_preview)
    .run()
}

fn main() -> ExitCode {
    let args = cli::parse::<VideoArgs>();
    let media = BananaEmailBannerMedia::prepare().expect("media");
    match args.app.format {
        BannerFormat::Header => {
            let video = HeaderBannerVideo { media: &media };
            run_video(&video, &media, args, HEADER_WIDTH, HEADER_HEIGHT)
        }
        BannerFormat::Search => {
            let video = SearchBannerVideo { media: &media };
            run_video(&video, &media, args, SEARCH_WIDTH, SEARCH_HEIGHT)
        }
    }
}
