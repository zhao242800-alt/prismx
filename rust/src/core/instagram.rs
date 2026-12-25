use crate::core::models::{AppSettings, MediaKind, ParsedMedia, ParsedTweet};
use crate::core::parser::{
    extract_meta_tags, guess_image_ext, resolve_redirect, truncate_preview,
};
use anyhow::{anyhow, Result};
use regex::Regex;
use reqwest::Client;
use std::collections::HashSet;
use std::sync::LazyLock;

const DISCORD_BOT_UA: &str =
    "Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)";
const TELEGRAM_BOT_UA: &str = "TelegramBot (like TwitterBot)";
const DESKTOP_CHROME_UA: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36";

const INSTAFIX_BASE: &str = "https://uuinstagram.com";
const KKINSTA_BASE: &str = "https://kkinstagram.com";
const MAX_CAROUSEL_ITEMS: usize = 20;

static IG_POST_URL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)https?://(?:www\.|m\.)?(?:instagram\.com|instagr\.am|uuinstagram\.com|kkinstagram\.com|ddinstagram\.com|eeinstagram\.com)/(?:[A-Za-z0-9_.]+/)?(p|reel|reels|tv)/([A-Za-z0-9_-]+)",
    )
    .unwrap()
});

static IG_SHARE_URL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)https?://(?:www\.|m\.)?(?:instagram\.com|instagr\.am)/share/(?:(?:p|reel|reels)/)?([A-Za-z0-9_-]+)",
    )
    .unwrap()
});

static IG_URL_USERNAME_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)instagram\.com/([A-Za-z0-9_.]+)/(?:p|reel|reels|tv)/").unwrap()
});

pub fn extract_instagram_url(text: &str) -> Option<String> {
    if let Some(m) = IG_SHARE_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    if let Some(m) = IG_POST_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    None
}

pub fn extract_shortcode(url: &str) -> Option<(String, String)> {
    if IG_SHARE_URL_RE.is_match(url) {
        return None;
    }
    let caps = IG_POST_URL_RE.captures(url)?;
    let raw_kind = caps.get(1)?.as_str().to_ascii_lowercase();
    let kind = if raw_kind == "reel" || raw_kind == "reels" {
        "reel".to_string()
    } else {
        "p".to_string()
    };
    let shortcode = caps.get(2)?.as_str().to_string();
    Some((kind, shortcode))
}

pub fn extract_content_id(url: &str) -> Option<String> {
    extract_shortcode(url).map(|(_, sc)| format!("ig:{sc}"))
}

pub async fn resolve_and_parse(
    client: &Client,
    no_redirect_client: &Client,
    extracted_url: &str,
    settings: &AppSettings,
) -> Result<(String, ParsedTweet)> {
    let resolved_url = if IG_SHARE_URL_RE.is_match(extracted_url) {
        resolve_redirect(client, extracted_url, DESKTOP_CHROME_UA)
            .await
            .unwrap_or_else(|_| extracted_url.to_string())
    } else {
        extracted_url.to_string()
    };

    let (kind, shortcode) = extract_shortcode(&resolved_url)
        .ok_or_else(|| anyhow!("无法从 Instagram 链接提取帖子 ID: {resolved_url}"))?;
    let canonical_url = format!("https://www.instagram.com/{kind}/{shortcode}/");

    let mut errors = Vec::new();

    match parse_via_instafix(client, &kind, &shortcode, settings).await {
        Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
        Ok(_) => errors.push("InstaFix: 未提取到媒体".to_string()),
        Err(e) => {
            let msg = e.to_string();
            if msg.contains("开启「下载图片」") {
                return Err(e);
            }
            errors.push(format!("InstaFix: {msg}"));
        }
    }

    match parse_via_kkinstagram(client, no_redirect_client, &kind, &shortcode, settings).await {
        Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
        Ok(_) => errors.push("KKInstagram: 未提取到媒体".to_string()),
        Err(e) => {
            let msg = e.to_string();
            if msg.contains("开启「下载图片」") {
                return Err(e);
            }
            errors.push(format!("KKInstagram: {msg}"));
        }
    }

    if settings.enable_html_meta_fallback {
        match parse_via_official_og(client, &kind, &shortcode, settings).await {
            Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
            Ok(_) => errors.push("InstagramOG: 未提取到媒体标签".to_string()),
            Err(e) => {
                let msg = e.to_string();
                if msg.contains("开启「下载图片」") {
                    return Err(e);
                }
                errors.push(format!("InstagramOG: {msg}"));
            }
        }
    }

    Err(anyhow!("Instagram 解析失败 ({})", errors.join(" | ")))
}

async fn parse_via_instafix(
    client: &Client,
    kind: &str,
    shortcode: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let page_url = format!("{INSTAFIX_BASE}/{kind}/{shortcode}/");
    let resp = client
        .get(&page_url)
        .header("User-Agent", DISCORD_BOT_UA)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let html = resp.text().await?;
    let meta = extract_meta_tags(&html);

    let desc = meta.first(&["og:description", "description"]).unwrap_or("");
    if is_instafix_error_desc(desc) {
        return Err(anyhow!("{desc}"));
    }

    let author = extract_instafix_author(&meta);
    let text_preview = truncate_preview(Some(desc));

    let og_images: Vec<String> = meta
        .all(&["og:image", "og:image:secure_url", "twitter:image"])
        .into_iter()
        .map(|u| absolutize_url(INSTAFIX_BASE, u))
        .collect();
    let og_videos: Vec<String> = meta
        .all(&[
            "og:video",
            "og:video:secure_url",
            "og:video:url",
            "twitter:player:stream",
        ])
        .into_iter()
        .map(|u| absolutize_url(INSTAFIX_BASE, u))
        .collect();

    let is_carousel = og_images.iter().any(|u| u.contains("/grid/"));
    let mut media = Vec::new();
    let mut seen_urls = HashSet::new();
    let mut skipped_images = 0usize;

    if is_carousel {
        fetch_instafix_slides(
            client,
            shortcode,
            1,
            settings,
            &mut media,
            &mut seen_urls,
            &mut skipped_images,
        )
        .await;
    } else if let Some(video_url) = og_videos.into_iter().next() {
        let thumb = og_images
            .into_iter()
            .find(|u| !u.contains("/grid/"))
            .unwrap_or_else(|| format!("{INSTAFIX_BASE}/images/{shortcode}/1"));
        seen_urls.insert(video_url.clone());
        media.push(ParsedMedia {
            kind: MediaKind::Video,
            url: video_url,
            thumb_url: thumb,
            width: 0,
            height: 0,
            bitrate: 0,
            ext: "mp4".to_string(),
        });
        // Mixed video/photo carousels under /p/{sc} may not advertise /grid/ on slide 1
        if kind == "p" {
            fetch_instafix_slides(
                client,
                shortcode,
                2,
                settings,
                &mut media,
                &mut seen_urls,
                &mut skipped_images,
            )
            .await;
        }
    } else if let Some(img_url) = og_images.into_iter().find(|u| !u.contains("/grid/")) {
        seen_urls.insert(img_url.clone());
        if settings.download_images {
            let ext = guess_ig_image_ext(&img_url);
            media.push(ParsedMedia {
                kind: MediaKind::Image,
                url: img_url.clone(),
                thumb_url: img_url,
                width: 0,
                height: 0,
                bitrate: 0,
                ext,
            });
        } else {
            skipped_images += 1;
        }
        if kind == "p" {
            fetch_instafix_slides(
                client,
                shortcode,
                2,
                settings,
                &mut media,
                &mut seen_urls,
                &mut skipped_images,
            )
            .await;
        }
    }

    if media.is_empty() && skipped_images > 0 {
        return Err(anyhow!("该 Instagram 帖子仅包含图片，请在设置中开启「下载图片」"));
    }

    Ok(ParsedTweet {
        tweet_id: format!("ig:{shortcode}"),
        author,
        text_preview,
        media,
    })
}

async fn fetch_instafix_slides(
    client: &Client,
    shortcode: &str,
    start_idx: usize,
    settings: &AppSettings,
    media: &mut Vec<ParsedMedia>,
    seen_urls: &mut HashSet<String>,
    skipped_images: &mut usize,
) {
    for idx in start_idx..=MAX_CAROUSEL_ITEMS {
        let slide_url = format!("{INSTAFIX_BASE}/p/{shortcode}/{idx}");
        let s_resp = match client
            .get(&slide_url)
            .header("User-Agent", DISCORD_BOT_UA)
            .send()
            .await
        {
            Ok(r) if r.status().is_success() => r,
            _ => break,
        };
        let s_html = match s_resp.text().await {
            Ok(t) => t,
            Err(_) => break,
        };
        let s_meta = extract_meta_tags(&s_html);
        let s_desc = s_meta.first(&["og:description"]).unwrap_or("");
        if is_instafix_error_desc(s_desc) {
            break;
        }
        let s_video = s_meta
            .first(&[
                "og:video",
                "og:video:secure_url",
                "og:video:url",
                "twitter:player:stream",
            ])
            .map(|u| absolutize_url(INSTAFIX_BASE, u));
        let s_image = s_meta
            .first(&["og:image", "og:image:secure_url", "twitter:image"])
            .filter(|u| !u.contains("/grid/"))
            .map(|u| absolutize_url(INSTAFIX_BASE, u));

        if let Some(video_url) = s_video {
            if !seen_urls.insert(video_url.clone()) {
                break;
            }
            let thumb = s_image
                .unwrap_or_else(|| format!("{INSTAFIX_BASE}/images/{shortcode}/{idx}"));
            media.push(ParsedMedia {
                kind: MediaKind::Video,
                url: video_url,
                thumb_url: thumb,
                width: 0,
                height: 0,
                bitrate: 0,
                ext: "mp4".to_string(),
            });
        } else if let Some(img_url) = s_image {
            if !seen_urls.insert(img_url.clone()) {
                break;
            }
            if settings.download_images {
                let ext = guess_ig_image_ext(&img_url);
                media.push(ParsedMedia {
                    kind: MediaKind::Image,
                    url: img_url.clone(),
                    thumb_url: img_url,
                    width: 0,
                    height: 0,
                    bitrate: 0,
                    ext,
                });
            } else {
                *skipped_images += 1;
            }
        } else {
            break;
        }
    }
}

async fn parse_via_kkinstagram(
    client: &Client,
    no_redirect_client: &Client,
    kind: &str,
    shortcode: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let url = format!("{KKINSTA_BASE}/{kind}/{shortcode}/");
    let resp = no_redirect_client
        .get(&url)
        .header("User-Agent", TELEGRAM_BOT_UA)
        .send()
        .await?;

    if !resp.status().is_redirection() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let location = resp
        .headers()
        .get(reqwest::header::LOCATION)
        .and_then(|v| v.to_str().ok())
        .ok_or_else(|| anyhow!("缺少重定向地址"))?
        .to_string();

    if !(location.contains("fbcdn.net") || location.contains("cdninstagram.com")) {
        return Err(anyhow!("非媒体重定向目标"));
    }

    let is_video = location.to_ascii_lowercase().contains(".mp4")
        || location.contains("/v/t16/")
        || location.contains("/v/t50/");

    let (author, text_preview, og_thumb) = fetch_official_og_summary(client, kind, shortcode)
        .await
        .unwrap_or_else(|| ("instagram".to_string(), String::new(), String::new()));

    let mut media = Vec::new();
    if is_video {
        media.push(ParsedMedia {
            kind: MediaKind::Video,
            url: location,
            thumb_url: og_thumb,
            width: 0,
            height: 0,
            bitrate: 0,
            ext: "mp4".to_string(),
        });
    } else if settings.download_images {
        let ext = guess_ig_image_ext(&location);
        media.push(ParsedMedia {
            kind: MediaKind::Image,
            url: location.clone(),
            thumb_url: location,
            width: 0,
            height: 0,
            bitrate: 0,
            ext,
        });
    } else {
        return Err(anyhow!("该 Instagram 帖子仅包含图片，请在设置中开启「下载图片」"));
    }

    Ok(ParsedTweet {
        tweet_id: format!("ig:{shortcode}"),
        author,
        text_preview,
        media,
    })
}

async fn parse_via_official_og(
    client: &Client,
    kind: &str,
    shortcode: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let url = format!("https://www.instagram.com/{kind}/{shortcode}/");
    let resp = client
        .get(&url)
        .header("User-Agent", TELEGRAM_BOT_UA)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let html = resp.text().await?;
    let meta = extract_meta_tags(&html);

    let author = extract_official_og_author(&meta);
    let desc = meta.first(&["og:description", "description"]).unwrap_or("");
    let text_preview = truncate_preview(Some(desc));

    let og_video = meta.first(&["og:video", "og:video:secure_url", "og:video:url"]);
    let og_image = meta
        .first(&["og:image", "og:image:secure_url"])
        .filter(|u| !u.contains("static.cdninstagram.com/rsrc.php"));

    let mut media = Vec::new();
    if let Some(video_url) = og_video {
        media.push(ParsedMedia {
            kind: MediaKind::Video,
            url: video_url.to_string(),
            thumb_url: og_image.unwrap_or("").to_string(),
            width: 0,
            height: 0,
            bitrate: 0,
            ext: "mp4".to_string(),
        });
    } else if let Some(img_url) = og_image {
        if settings.download_images {
            let ext = guess_ig_image_ext(img_url);
            media.push(ParsedMedia {
                kind: MediaKind::Image,
                url: img_url.to_string(),
                thumb_url: img_url.to_string(),
                width: 0,
                height: 0,
                bitrate: 0,
                ext,
            });
        } else {
            return Err(anyhow!("该 Instagram 帖子仅包含图片，请在设置中开启「下载图片」"));
        }
    }

    Ok(ParsedTweet {
        tweet_id: format!("ig:{shortcode}"),
        author,
        text_preview,
        media,
    })
}

async fn fetch_official_og_summary(
    client: &Client,
    kind: &str,
    shortcode: &str,
) -> Option<(String, String, String)> {
    let url = format!("https://www.instagram.com/{kind}/{shortcode}/");
    let resp = client
        .get(&url)
        .header("User-Agent", TELEGRAM_BOT_UA)
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let html = resp.text().await.ok()?;
    let meta = extract_meta_tags(&html);
    let author = extract_official_og_author(&meta);
    let desc = meta.first(&["og:description", "description"]).unwrap_or("");
    let thumb = meta
        .first(&["og:image", "og:image:secure_url"])
        .filter(|u| !u.contains("static.cdninstagram.com/rsrc.php"))
        .unwrap_or("")
        .to_string();
    Some((author, truncate_preview(Some(desc)), thumb))
}

fn is_instafix_error_desc(desc: &str) -> bool {
    let lower = desc.trim().to_ascii_lowercase();
    lower == "post not found"
        || lower == "media number out of range"
        || lower.starts_with("post not found")
        || lower.starts_with("unable to")
}

fn extract_instafix_author(meta: &crate::core::parser::MetaMap) -> String {
    if let Some(title) = meta.first(&["twitter:title", "og:title"]) {
        let cleaned = title.trim().trim_start_matches('@').trim();
        if !cleaned.is_empty()
            && !cleaned.eq_ignore_ascii_case("instafix")
            && !cleaned.eq_ignore_ascii_case("fix instagram embeds")
        {
            return cleaned.to_string();
        }
    }
    extract_official_og_author(meta)
}

fn extract_official_og_author(meta: &crate::core::parser::MetaMap) -> String {
    if let Some(og_url) = meta.first(&["og:url"]) {
        if let Some(caps) = IG_URL_USERNAME_RE.captures(og_url) {
            if let Some(name) = caps.get(1) {
                let s = name.as_str();
                if !matches!(s, "p" | "reel" | "reels" | "tv" | "share") {
                    return s.to_string();
                }
            }
        }
    }
    if let Some(title) = meta.first(&["og:title"]) {
        if let Some(pos) = title.find(" on Instagram") {
            let name = title[..pos].trim();
            if !name.is_empty() {
                return name.to_string();
            }
        }
    }
    "instagram".to_string()
}

fn absolutize_url(base: &str, raw: &str) -> String {
    if raw.starts_with("http://") || raw.starts_with("https://") {
        raw.to_string()
    } else if raw.starts_with('/') {
        format!("{}{raw}", base.trim_end_matches('/'))
    } else {
        format!("{}/{raw}", base.trim_end_matches('/'))
    }
}

fn guess_ig_image_ext(url: &str) -> String {
    let lower = url.to_ascii_lowercase();
    if lower.contains(".png") || lower.contains("format=png") {
        "png".to_string()
    } else if lower.contains(".webp") || lower.contains("format=webp") {
        "webp".to_string()
    } else {
        guess_image_ext(url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_instagram_urls_and_shortcodes() {
        assert_eq!(
            extract_instagram_url("快看 https://www.instagram.com/reel/Co3tkGLL8nl/?igsh=abc"),
            Some("https://www.instagram.com/reel/Co3tkGLL8nl".to_string())
        );
        assert_eq!(
            extract_shortcode("https://www.instagram.com/world_record_egg/p/BsOGulcndj-/"),
            Some(("p".to_string(), "BsOGulcndj-".to_string()))
        );
        assert_eq!(
            extract_shortcode("https://www.instagram.com/reels/Co3tkGLL8nl/"),
            Some(("reel".to_string(), "Co3tkGLL8nl".to_string()))
        );
        assert_eq!(
            extract_instagram_url("share https://www.instagram.com/share/reel/BAJ123abc"),
            Some("https://www.instagram.com/share/reel/BAJ123abc".to_string())
        );
        assert_eq!(
            extract_shortcode("https://www.instagram.com/share/reel/BAJ123abc"),
            None
        );
        assert_eq!(
            extract_shortcode("https://www.instagram.com/share/p/BAJ123abc"),
            None
        );
        assert_eq!(
            extract_instagram_url("share https://www.instagram.com/share/BAJ123abc"),
            Some("https://www.instagram.com/share/BAJ123abc".to_string())
        );
    }
}
