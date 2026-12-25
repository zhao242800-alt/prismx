use crate::core::models::{AppSettings, MediaKind, ParsedMedia, ParsedTweet};
use crate::core::parser::{guess_image_ext, resolve_redirect, truncate_preview};
use anyhow::{anyhow, Result};
use regex::Regex;
use reqwest::Client;
use serde_json::Value;
use std::sync::LazyLock;

pub const MOBILE_SAFARI_UA: &str =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

static DY_SHORT_URL_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)https?://v\.douyin\.com/[A-Za-z0-9_-]+/?").unwrap());

static DY_DIRECT_URL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)https?://(?:www\.|m\.)?(?:douyin|iesdouyin)\.com/(?:share/)?(video|note|slides)/(\d+)",
    )
    .unwrap()
});

static DY_MODAL_URL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)https?://(?:www\.|m\.)?douyin\.com/[A-Za-z0-9._~:/?#\[\]@!$&'*+;=,%-]*[?&]modal_id=(\d+)")
        .unwrap()
});

static DY_ID_IN_PATH_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)/(?:video|note|slides)/(\d{10,22})").unwrap());

static DY_MODAL_ID_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)[?&]modal_id=(\d{10,22})").unwrap());

pub fn extract_douyin_url(text: &str) -> Option<String> {
    if let Some(m) = DY_DIRECT_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    if let Some(m) = DY_SHORT_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    if let Some(m) = DY_MODAL_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    None
}

pub fn extract_aweme_id(url: &str) -> Option<(bool, String)> {
    if let Some(caps) = DY_DIRECT_URL_RE.captures(url) {
        let kind = caps.get(1)?.as_str().to_ascii_lowercase();
        let id = caps.get(2)?.as_str().to_string();
        return Some((kind == "note" || kind == "slides", id));
    }
    if let Some(caps) = DY_ID_IN_PATH_RE.captures(url) {
        let id = caps.get(1)?.as_str().to_string();
        let is_note = url.to_ascii_lowercase().contains("/note/")
            || url.to_ascii_lowercase().contains("/slides/");
        return Some((is_note, id));
    }
    if let Some(caps) = DY_MODAL_ID_RE.captures(url) {
        let id = caps.get(1)?.as_str().to_string();
        let is_note = url.to_ascii_lowercase().contains("/note/");
        return Some((is_note, id));
    }
    None
}

pub fn extract_content_id(url: &str) -> Option<String> {
    extract_aweme_id(url).map(|(_, id)| format!("dy:{id}"))
}

pub async fn resolve_and_parse(
    direct_client: &Client,
    fallback_client: Option<&Client>,
    extracted_url: &str,
    settings: &AppSettings,
) -> Result<(String, ParsedTweet)> {
    let resolved_url = if DY_SHORT_URL_RE.is_match(extracted_url)
        && extract_aweme_id(extracted_url).is_none()
    {
        match resolve_redirect(direct_client, extracted_url, MOBILE_SAFARI_UA).await {
            Ok(u) => u,
            Err(direct_err) => {
                if let Some(proxy_client) = fallback_client {
                    resolve_redirect(proxy_client, extracted_url, MOBILE_SAFARI_UA)
                        .await
                        .unwrap_or_else(|_| extracted_url.to_string())
                } else {
                    return Err(anyhow!("抖音短链跳转失败: {direct_err}"));
                }
            }
        }
    } else {
        extracted_url.to_string()
    };

    let (prefer_note, aweme_id) = extract_aweme_id(&resolved_url)
        .ok_or_else(|| anyhow!("无法从抖音链接提取作品 ID: {resolved_url}"))?;

    let candidate_pages: Vec<(&str, String)> = if prefer_note {
        vec![
            (
                "note",
                format!("https://www.iesdouyin.com/share/note/{aweme_id}/"),
            ),
            (
                "slides",
                format!("https://www.iesdouyin.com/share/slides/{aweme_id}/"),
            ),
            (
                "video",
                format!("https://www.iesdouyin.com/share/video/{aweme_id}/"),
            ),
        ]
    } else {
        vec![
            (
                "video",
                format!("https://www.iesdouyin.com/share/video/{aweme_id}/"),
            ),
            (
                "note",
                format!("https://www.iesdouyin.com/share/note/{aweme_id}/"),
            ),
        ]
    };

    let mut last_error: Option<String> = None;

    for (kind, page_url) in candidate_pages {
        let html = match fetch_page_html(direct_client, fallback_client, &page_url).await {
            Ok(h) => h,
            Err(e) => {
                last_error = Some(format!("{kind}: {e}"));
                continue;
            }
        };

        let Some(router_json_str) = extract_router_data_json(&html) else {
            last_error = Some(format!("{kind}: 页面未包含 _ROUTER_DATA"));
            continue;
        };

        let router_val: Value = match serde_json::from_str(&router_json_str) {
            Ok(v) => v,
            Err(e) => {
                last_error = Some(format!("{kind}: JSON 解析失败 ({e})"));
                continue;
            }
        };

        match parse_router_data(&router_val, &aweme_id, settings) {
            Ok(parsed) => {
                let canonical = if parsed
                    .media
                    .iter()
                    .all(|m| m.kind == MediaKind::Image)
                {
                    format!("https://www.douyin.com/note/{aweme_id}")
                } else {
                    format!("https://www.douyin.com/video/{aweme_id}")
                };
                return Ok((canonical, parsed));
            }
            Err(e) => {
                let msg = e.to_string();
                if msg.contains("开启「下载图片」") {
                    return Err(e);
                }
                last_error = Some(msg);
            }
        }
    }

    Err(anyhow!(
        "抖音解析失败: {}",
        last_error.unwrap_or_else(|| "未能获取作品数据".to_string())
    ))
}

async fn fetch_page_html(
    direct_client: &Client,
    fallback_client: Option<&Client>,
    url: &str,
) -> Result<String> {
    match fetch_once(direct_client, url).await {
        Ok(html) => Ok(html),
        Err(direct_err) => {
            if let Some(proxy_client) = fallback_client {
                fetch_once(proxy_client, url).await.map_err(|_| direct_err)
            } else {
                Err(direct_err)
            }
        }
    }
}

async fn fetch_once(client: &Client, url: &str) -> Result<String> {
    let resp = client
        .get(url)
        .header("User-Agent", MOBILE_SAFARI_UA)
        .header("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
        .header("Accept-Language", "zh-CN,zh;q=0.9")
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    Ok(resp.text().await?)
}

fn extract_router_data_json(html: &str) -> Option<String> {
    let marker_pos = html.find("window._ROUTER_DATA")?;
    let after_marker = &html[marker_pos..];
    let eq_pos = after_marker.find('=')?;
    let after_eq = &after_marker[eq_pos + 1..];
    let brace_offset = after_eq.find('{')?;
    let json_slice = &after_eq[brace_offset..];

    let mut depth = 0usize;
    let mut in_string = false;
    let mut escape = false;
    for (idx, ch) in json_slice.char_indices() {
        if in_string {
            if escape {
                escape = false;
            } else if ch == '\\' {
                escape = true;
            } else if ch == '"' {
                in_string = false;
            }
            continue;
        }
        match ch {
            '"' => in_string = true,
            '{' => depth += 1,
            '}' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    return Some(json_slice[..=idx].to_string());
                }
            }
            _ => {}
        }
    }
    None
}

fn parse_router_data(
    router_val: &Value,
    aweme_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let loader_data = router_val
        .get("loaderData")
        .and_then(|v| v.as_object())
        .ok_or_else(|| anyhow!("缺少 loaderData 字段"))?;

    let mut video_info_res: Option<&Value> = None;
    for val in loader_data.values() {
        if let Some(res) = val.get("videoInfoRes") {
            video_info_res = Some(res);
            break;
        }
    }

    let info_res = video_info_res.ok_or_else(|| anyhow!("缺少 videoInfoRes 字段"))?;
    let item_list = info_res.get("item_list").and_then(|v| v.as_array());

    let Some(item) = item_list.and_then(|arr| arr.first()) else {
        if let Some(filter) = info_res
            .get("filter_list")
            .and_then(|v| v.as_array())
            .and_then(|a| a.first())
        {
            let reason = filter
                .get("filter_reason")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let detail = filter
                .get("detail_msg")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    filter
                        .get("notice")
                        .and_then(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                });
            if let Some(msg) = detail {
                return Err(anyhow!("{msg}"));
            }
            let friendly = match reason {
                "SYSTEM_ITEM_NOT_EXIST" => "作品不存在或已被删除",
                "status_audit_self_see" | "status_self_see" => "该作品仅作者自己可见",
                "status_deleted" => "该作品已被作者删除",
                _ if !reason.is_empty() => reason,
                _ => "作品不可访问",
            };
            return Err(anyhow!("{friendly}"));
        }
        return Err(anyhow!("未获取到抖音作品信息"));
    };

    let author = item
        .pointer("/author/nickname")
        .and_then(|v| v.as_str())
        .filter(|s| !s.trim().is_empty())
        .or_else(|| {
            item.pointer("/author/unique_id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
        })
        .or_else(|| {
            item.pointer("/author/short_id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
        })
        .unwrap_or("douyin")
        .to_string();

    let text_preview = truncate_preview(item.get("desc").and_then(|v| v.as_str()));

    let mut media = Vec::new();

    // 1. Photo / Image Note / Slideshow posts
    if let Some(images) = item
        .get("images")
        .and_then(|v| v.as_array())
        .filter(|arr| !arr.is_empty())
    {
        let mut skipped_images = 0usize;
        for img in images {
            let width = img.get("width").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
            let height = img.get("height").and_then(|v| v.as_u64()).unwrap_or(0) as u32;

            if let Some(url) = pick_best_image_url(img.get("url_list").and_then(|v| v.as_array())) {
                if settings.download_images {
                    let ext = guess_douyin_image_ext(&url);
                    media.push(ParsedMedia {
                        kind: MediaKind::Image,
                        url: url.clone(),
                        thumb_url: url,
                        width,
                        height,
                        bitrate: 0,
                        ext,
                    });
                } else {
                    skipped_images += 1;
                }
            } else if let Some(live_vid) = extract_video_url_from_node(img.get("video"), settings) {
                media.push(ParsedMedia {
                    kind: MediaKind::Video,
                    url: live_vid.0,
                    thumb_url: String::new(),
                    width: live_vid.2.max(width),
                    height: live_vid.3.max(height),
                    bitrate: live_vid.1,
                    ext: "mp4".to_string(),
                });
            }
        }

        if media.is_empty() && skipped_images > 0 {
            return Err(anyhow!("该抖音作品为图文，请在设置中开启「下载图片」"));
        }

        if !media.is_empty() {
            return Ok(ParsedTweet {
                tweet_id: format!("dy:{aweme_id}"),
                author,
                text_preview,
                media,
            });
        }
    }

    // 2. Standard Video posts
    if let Some(video) = item.get("video") {
        let thumb_url = pick_best_image_url(
            video
                .pointer("/origin_cover/url_list")
                .and_then(|v| v.as_array()),
        )
        .or_else(|| pick_best_image_url(video.pointer("/cover/url_list").and_then(|v| v.as_array())))
        .unwrap_or_default();

        if let Some((play_url, bitrate, w, h)) = extract_video_url_from_node(Some(video), settings)
        {
            media.push(ParsedMedia {
                kind: MediaKind::Video,
                url: play_url,
                thumb_url,
                width: w,
                height: h,
                bitrate,
                ext: "mp4".to_string(),
            });
        }
    }

    if media.is_empty() {
        return Err(anyhow!("该抖音作品不包含可下载的视频或图片"));
    }

    Ok(ParsedTweet {
        tweet_id: format!("dy:{aweme_id}"),
        author,
        text_preview,
        media,
    })
}

fn extract_video_url_from_node(
    video_opt: Option<&Value>,
    settings: &AppSettings,
) -> Option<(String, u64, u32, u32)> {
    let video = video_opt?;
    let default_w = video.get("width").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
    let default_h = video.get("height").and_then(|v| v.as_u64()).unwrap_or(0) as u32;

    // Prefer bit_rate variants if present
    if let Some(bit_rates) = video
        .get("bit_rate")
        .and_then(|v| v.as_array())
        .filter(|arr| !arr.is_empty())
    {
        let mut variants: Vec<(String, u64, u32, u32, bool)> = Vec::new();
        for br in bit_rates {
            let bitrate = br.get("bit_rate").and_then(|v| v.as_u64()).unwrap_or(0);
            let is_h265 = br.get("is_h265").and_then(|v| v.as_i64()).unwrap_or(0) == 1;
            let pa = br.get("play_addr");
            let w = pa
                .and_then(|p| p.get("width"))
                .and_then(|v| v.as_u64())
                .unwrap_or(default_w as u64) as u32;
            let h = pa
                .and_then(|p| p.get("height"))
                .and_then(|v| v.as_u64())
                .unwrap_or(default_h as u64) as u32;
            if let Some(raw_url) = pa
                .and_then(|p| p.get("url_list"))
                .and_then(|v| v.as_array())
                .and_then(|arr| arr.iter().filter_map(|x| x.as_str()).find(|s| !s.is_empty()))
            {
                variants.push((strip_douyin_watermark(raw_url), bitrate, w, h, is_h265));
            }
        }
        if !variants.is_empty() {
            // Prefer H.264 for widest Android/gallery compatibility unless only H.265 exists
            let h264: Vec<_> = variants.iter().filter(|v| !v.4).cloned().collect();
            let mut pool = if h264.is_empty() { variants } else { h264 };
            pool.sort_by_key(|v| (v.1, v.2 * v.3));
            let picked = match settings.preferred_quality.as_str() {
                "720p" => pool
                    .iter()
                    .rev()
                    .find(|v| v.3 == 0 || v.3.min(v.2) <= 720)
                    .cloned()
                    .or_else(|| pool.first().cloned()),
                "480p" => pool
                    .iter()
                    .rev()
                    .find(|v| v.3 == 0 || v.3.min(v.2) <= 480)
                    .cloned()
                    .or_else(|| pool.first().cloned()),
                _ => pool.last().cloned(),
            };
            if let Some(v) = picked {
                return Some((v.0, v.1, v.2, v.3));
            }
        }
    }

    // Fallback to video.play_addr.url_list / uri
    if let Some(raw_url) = video
        .pointer("/play_addr/url_list")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.iter().filter_map(|x| x.as_str()).find(|s| !s.is_empty()))
    {
        return Some((strip_douyin_watermark(raw_url), 0, default_w, default_h));
    }
    if let Some(uri) = video
        .pointer("/play_addr/uri")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
    {
        let url = format!("https://aweme.snssdk.com/aweme/v1/play/?video_id={uri}&ratio=720p&line=0");
        return Some((url, 0, default_w, default_h));
    }

    None
}

pub fn strip_douyin_watermark(url: &str) -> String {
    url.replace("/playwm/", "/play/")
        .replace("playwm", "play")
}

fn pick_best_image_url(url_list: Option<&Vec<Value>>) -> Option<String> {
    let urls: Vec<&str> = url_list?
        .iter()
        .filter_map(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .collect();
    if urls.is_empty() {
        return None;
    }
    if let Some(u) = urls.iter().find(|u| {
        let l = u.to_ascii_lowercase();
        (l.contains(".jpeg") || l.contains(".jpg")) && !l.contains(".heic")
    }) {
        return Some((*u).to_string());
    }
    if let Some(u) = urls.iter().find(|u| u.to_ascii_lowercase().contains(".png")) {
        return Some((*u).to_string());
    }
    if let Some(u) = urls.iter().find(|u| u.to_ascii_lowercase().contains(".webp")) {
        return Some((*u).to_string());
    }
    if let Some(u) = urls.iter().find(|u| !u.to_ascii_lowercase().contains(".heic")) {
        return Some((*u).to_string());
    }
    Some(urls[0].to_string())
}

fn guess_douyin_image_ext(url: &str) -> String {
    let lower = url.to_ascii_lowercase();
    if lower.contains(".png") {
        "png".to_string()
    } else if lower.contains(".webp") {
        "webp".to_string()
    } else if lower.contains(".jpeg") || lower.contains(".jpg") {
        "jpg".to_string()
    } else {
        guess_image_ext(url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_douyin_urls_and_ids() {
        assert_eq!(
            extract_douyin_url("7.61 复制打开抖音，看看作品 https://v.douyin.com/iYabc123/ 06/28"),
            Some("https://v.douyin.com/iYabc123/".to_string())
        );
        assert_eq!(
            extract_aweme_id("https://www.douyin.com/video/7345492945006595379"),
            Some((false, "7345492945006595379".to_string()))
        );
        assert_eq!(
            extract_aweme_id("https://www.iesdouyin.com/share/note/7345492945006595379/"),
            Some((true, "7345492945006595379".to_string()))
        );
        assert_eq!(
            extract_douyin_url("快看https://www.douyin.com/video/7345492945006595379，太好笑了"),
            Some("https://www.douyin.com/video/7345492945006595379".to_string())
        );
        assert_eq!(
            extract_aweme_id("https://www.douyin.com/discover?modal_id=7345492945006595379"),
            Some((false, "7345492945006595379".to_string()))
        );
    }

    #[test]
    fn parse_router_data_video_and_note() {
        let html = r#"<script>window._ROUTER_DATA = {"loaderData":{"video_(id)\u002Fpage":{"videoInfoRes":{"item_list":[{"author":{"nickname":"测试作者"},"desc":"测试标题","video":{"width":1280,"height":720,"play_addr":{"url_list":["https:\u002F\u002Faweme.snssdk.com\u002Faweme\u002Fv1\u002Fplaywm\u002F?video_id=abc&ratio=720p&line=0"]},"cover":{"url_list":["https:\u002F\u002Fp26.douyinpic.com\u002Fa.jpeg"]}}}]}}}}</script>"#;
        let json_str = extract_router_data_json(html).unwrap();
        let val: Value = serde_json::from_str(&json_str).unwrap();
        let parsed = parse_router_data(&val, "7345492945006595379", &AppSettings::default()).unwrap();
        assert_eq!(parsed.tweet_id, "dy:7345492945006595379");
        assert_eq!(parsed.author, "测试作者");
        assert_eq!(parsed.media.len(), 1);
        assert_eq!(parsed.media[0].kind, MediaKind::Video);
        assert!(parsed.media[0].url.contains("/play/?video_id=abc"));
        assert!(!parsed.media[0].url.contains("playwm"));

        let note_html = r#"<script>window._ROUTER_DATA = {"loaderData":{"note_(id)\u002Fpage":{"videoInfoRes":{"item_list":[{"author":{"nickname":"图文博主"},"desc":"九宫格","images":[{"width":1080,"height":1440,"url_list":["https:\u002F\u002Fp3.douyinpic.com\u002F1.heic","https:\u002F\u002Fp3.douyinpic.com\u002F1.jpeg"]},{"width":1080,"height":1440,"url_list":["https:\u002F\u002Fp3.douyinpic.com\u002F2.webp"]}]}]}}}}</script>"#;
        let note_json = extract_router_data_json(note_html).unwrap();
        let note_val: Value = serde_json::from_str(&note_json).unwrap();
        let note_parsed =
            parse_router_data(&note_val, "7345492945006595380", &AppSettings::default()).unwrap();
        assert_eq!(note_parsed.media.len(), 2);
        assert_eq!(note_parsed.media[0].kind, MediaKind::Image);
        assert!(note_parsed.media[0].url.ends_with(".jpeg"));
        assert_eq!(note_parsed.media[0].ext, "jpg");
        assert_eq!(note_parsed.media[1].ext, "webp");
    }
}
