use crate::core::douyin;
use crate::core::instagram;
use crate::core::models::{AppSettings, MediaKind, ParsedMedia, ParsedTweet};
use anyhow::{anyhow, Result};
use regex::Regex;
use reqwest::Client;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::LazyLock;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Platform {
    X,
    Instagram,
    Douyin,
}

impl Platform {
    pub fn label(self) -> &'static str {
        match self {
            Platform::X => "X",
            Platform::Instagram => "Instagram",
            Platform::Douyin => "抖音",
        }
    }

    pub fn detect_from_url(url: &str) -> Self {
        let lower = url.to_ascii_lowercase();
        if lower.contains("douyin.com")
            || lower.contains("iesdouyin.com")
            || lower.contains("douyinvod.com")
            || lower.contains("douyinpic.com")
            || lower.contains("snssdk.com")
            || lower.contains("byteimg.com")
        {
            Platform::Douyin
        } else if lower.contains("instagram.com")
            || lower.contains("instagr.am")
            || lower.contains("uuinstagram.com")
            || lower.contains("kkinstagram.com")
            || lower.contains("ddinstagram.com")
            || lower.contains("eeinstagram.com")
            || lower.contains("cdninstagram.com")
            || lower.contains("fbcdn.net")
        {
            Platform::Instagram
        } else {
            Platform::X
        }
    }
}

pub(crate) struct MetaMap {
    entries: HashMap<String, Vec<String>>,
}

impl MetaMap {
    pub(crate) fn first(&self, keys: &[&str]) -> Option<&str> {
        for key in keys {
            if let Some(v) = self.entries.get(*key).and_then(|list| list.first()) {
                return Some(v.as_str());
            }
        }
        None
    }

    pub(crate) fn all(&self, keys: &[&str]) -> Vec<&str> {
        let mut out = Vec::new();
        for key in keys {
            if let Some(list) = self.entries.get(*key) {
                for v in list {
                    if !out.contains(&v.as_str()) {
                        out.push(v.as_str());
                    }
                }
            }
        }
        out
    }
}

pub(crate) fn extract_meta_tags(html: &str) -> MetaMap {
    let mut entries: HashMap<String, Vec<String>> = HashMap::new();
    let mut push = |raw_key: &str, raw_val: &str| {
        let key = raw_key.trim().to_ascii_lowercase();
        let val = html_unescape(raw_val.trim());
        if key.is_empty() || val.is_empty() {
            return;
        }
        let list = entries.entry(key).or_default();
        if !list.contains(&val) {
            list.push(val);
        }
    };
    for cap in META_PROP_CONTENT_RE.captures_iter(html) {
        if let (Some(k), Some(v)) = (cap.get(1), cap.get(2)) {
            push(k.as_str(), v.as_str());
        }
    }
    for cap in META_CONTENT_PROP_RE.captures_iter(html) {
        if let (Some(v), Some(k)) = (cap.get(1), cap.get(2)) {
            push(k.as_str(), v.as_str());
        }
    }
    MetaMap { entries }
}

const DEFAULT_FX_API: &str = "https://api.fxtwitter.com";
const DEFAULT_VX_API: &str = "https://api.vxtwitter.com";
const DEFAULT_GRAPHQL_QUERY_ID: &str = "zAz9764BcLZOJ0JU2wrd1A";
const X_WEB_BEARER: &str =
    "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";

static STATUS_URL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)https?://(?:www\.|mobile\.)?(?:x|twitter|fxtwitter|vxtwitter|fixupx|fixvx|twittpr)\.com/(?:i/web|[A-Za-z0-9_]+)/status/(\d+)",
    )
    .unwrap()
});

static SHORT_URL_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)https?://t\.co/[A-Za-z0-9]+").unwrap());

static ANY_STATUS_ID_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)/status/(\d+)").unwrap());

static META_PROP_CONTENT_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r#"(?is)<meta[^>]+(?:property|name)=["']([^"']+)["'][^>]+content=["']([^"']+)["']"#,
    )
    .unwrap()
});

static META_CONTENT_PROP_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r#"(?is)<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']([^"']+)["']"#,
    )
    .unwrap()
});

static RES_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"/(\d{2,4})x(\d{2,4})/").unwrap());

pub fn extract_supported_url(text: &str) -> Option<(Platform, String)> {
    if let Some(u) = extract_x_only_url(text) {
        return Some((Platform::X, u));
    }
    if let Some(u) = instagram::extract_instagram_url(text) {
        return Some((Platform::Instagram, u));
    }
    if let Some(u) = douyin::extract_douyin_url(text) {
        return Some((Platform::Douyin, u));
    }
    None
}

pub fn extract_x_url(text: &str) -> Option<String> {
    extract_supported_url(text).map(|(_, u)| u)
}

fn extract_x_only_url(text: &str) -> Option<String> {
    if let Some(m) = STATUS_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    if let Some(m) = SHORT_URL_RE.find(text) {
        return Some(m.as_str().to_string());
    }
    None
}

pub fn extract_content_id(platform: Platform, url: &str) -> Option<String> {
    match platform {
        Platform::X => extract_tweet_id(url),
        Platform::Instagram => instagram::extract_content_id(url),
        Platform::Douyin => douyin::extract_content_id(url),
    }
}

pub fn extract_tweet_id(url: &str) -> Option<String> {
    if let Some(caps) = STATUS_URL_RE.captures(url) {
        return caps.get(1).map(|m| m.as_str().to_string());
    }
    if let Some(caps) = ANY_STATUS_ID_RE.captures(url) {
        return caps.get(1).map(|m| m.as_str().to_string());
    }
    None
}

pub async fn resolve_and_parse(
    client: &Client,
    direct_client: &Client,
    no_redirect_client: &Client,
    raw_text: &str,
    settings: &AppSettings,
) -> Result<(Platform, String, ParsedTweet)> {
    let (platform, extracted) = extract_supported_url(raw_text)
        .ok_or_else(|| anyhow!("未识别到有效的 X / Instagram / 抖音链接"))?;

    match platform {
        Platform::X => {
            let (canonical, parsed) = parse_x_url(client, &extracted, settings).await?;
            Ok((Platform::X, canonical, parsed))
        }
        Platform::Instagram => {
            let (canonical, parsed) =
                instagram::resolve_and_parse(client, no_redirect_client, &extracted, settings)
                    .await?;
            Ok((Platform::Instagram, canonical, parsed))
        }
        Platform::Douyin => {
            let proxy_fallback = if settings.proxy_url.trim().is_empty() {
                None
            } else {
                Some(client)
            };
            let (canonical, parsed) =
                douyin::resolve_and_parse(direct_client, proxy_fallback, &extracted, settings)
                    .await?;
            Ok((Platform::Douyin, canonical, parsed))
        }
    }
}

async fn parse_x_url(
    client: &Client,
    extracted: &str,
    settings: &AppSettings,
) -> Result<(String, ParsedTweet)> {
    let canonical_url = if extracted.contains("t.co/") {
        resolve_redirect(client, extracted, "Mozilla/5.0 (Linux; Android 14) PrismX/1.0")
            .await
            .unwrap_or_else(|_| extracted.to_string())
    } else {
        extracted.to_string()
    };

    let tweet_id = extract_tweet_id(&canonical_url)
        .ok_or_else(|| anyhow!("无法从链接中提取推文 ID: {}", canonical_url))?;

    let mut errors = Vec::new();

    match parse_via_fxtwitter(client, &tweet_id, settings).await {
        Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
        Ok(_) => errors.push("FxTwitter: 该推文不包含可下载媒体".to_string()),
        Err(e) => errors.push(format!("FxTwitter: {e}")),
    }

    match parse_via_vxtwitter(client, &tweet_id, settings).await {
        Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
        Ok(_) => errors.push("VxTwitter: 该推文不包含可下载媒体".to_string()),
        Err(e) => errors.push(format!("VxTwitter: {e}")),
    }

    if settings.enable_graphql_fallback && !settings.x_cookie.trim().is_empty() {
        match parse_via_graphql(client, &tweet_id, settings).await {
            Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
            Ok(_) => errors.push("GraphQL: 该推文不包含可下载媒体".to_string()),
            Err(e) => errors.push(format!("GraphQL: {e}")),
        }
    }

    match parse_via_syndication(client, &tweet_id, settings).await {
        Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
        Ok(_) => errors.push("Syndication: 该推文不包含可下载媒体".to_string()),
        Err(e) => errors.push(format!("Syndication: {e}")),
    }

    if settings.enable_html_meta_fallback {
        match parse_via_html_meta(client, &tweet_id, settings).await {
            Ok(parsed) if !parsed.media.is_empty() => return Ok((canonical_url, parsed)),
            Ok(_) => errors.push("HTMLMeta: 未提取到媒体标签".to_string()),
            Err(e) => errors.push(format!("HTMLMeta: {e}")),
        }
    }

    Err(anyhow!("解析失败 ({})", errors.join(" | ")))
}

pub(crate) async fn resolve_redirect(
    client: &Client,
    url: &str,
    user_agent: &str,
) -> Result<String> {
    if let Ok(resp) = client.head(url).header("User-Agent", user_agent).send().await {
        let final_url = resp.url().to_string();
        if final_url != url {
            return Ok(final_url);
        }
    }
    let resp = client.get(url).header("User-Agent", user_agent).send().await?;
    Ok(resp.url().to_string())
}

async fn parse_via_fxtwitter(
    client: &Client,
    tweet_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let base = normalize_base_url(&settings.fx_api_base, DEFAULT_FX_API);
    let api_url = format!("{base}/status/{tweet_id}");
    let resp = client
        .get(&api_url)
        .header("User-Agent", "PrismX/1.0")
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let json: Value = resp.json().await?;
    let tweet = json
        .get("tweet")
        .ok_or_else(|| anyhow!("missing tweet field"))?;

    let author = tweet
        .pointer("/author/screen_name")
        .and_then(|v| v.as_str())
        .unwrap_or("unknown")
        .to_string();
    let text_preview = truncate_preview(tweet.get("text").and_then(|v| v.as_str()));

    let mut media_list = Vec::new();
    if let Some(items) = tweet.pointer("/media/all").and_then(|v| v.as_array()) {
        for item in items {
            if let Some(m) = parse_fx_media_item(item, settings) {
                media_list.push(m);
            }
        }
    } else {
        if let Some(videos) = tweet.pointer("/media/videos").and_then(|v| v.as_array()) {
            for item in videos {
                if let Some(m) = parse_fx_media_item(item, settings) {
                    media_list.push(m);
                }
            }
        }
        if settings.download_images {
            if let Some(photos) = tweet.pointer("/media/photos").and_then(|v| v.as_array()) {
                for item in photos {
                    if let Some(m) = parse_fx_media_item(item, settings) {
                        media_list.push(m);
                    }
                }
            }
        }
    }

    Ok(ParsedTweet {
        tweet_id: tweet_id.to_string(),
        author,
        text_preview,
        media: media_list,
    })
}

fn parse_fx_media_item(item: &Value, settings: &AppSettings) -> Option<ParsedMedia> {
    let mtype = item.get("type").and_then(|v| v.as_str()).unwrap_or("");
    let thumb_url = item
        .get("thumbnail_url")
        .and_then(|v| v.as_str())
        .or_else(|| item.get("url").and_then(|v| v.as_str()))
        .unwrap_or("")
        .to_string();
    let width = item.get("width").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
    let height = item.get("height").and_then(|v| v.as_u64()).unwrap_or(0) as u32;

    match mtype {
        "video" | "gif" => {
            if mtype == "gif" && !settings.download_gifs {
                return None;
            }
            let selected = pick_fx_variant(item, &settings.preferred_quality)
                .or_else(|| item.get("url").and_then(|v| v.as_str()).map(|u| (u.to_string(), 0u64, width, height)))?;
            Some(ParsedMedia {
                kind: if mtype == "gif" {
                    MediaKind::Gif
                } else {
                    MediaKind::Video
                },
                url: selected.0,
                thumb_url,
                width: selected.2,
                height: selected.3,
                bitrate: selected.1,
                ext: "mp4".to_string(),
            })
        }
        "photo" => {
            if !settings.download_images {
                return None;
            }
            let raw_url = item.get("url").and_then(|v| v.as_str())?;
            let url = prefer_orig_image(raw_url);
            let ext = guess_image_ext(&url);
            Some(ParsedMedia {
                kind: MediaKind::Image,
                url,
                thumb_url,
                width,
                height,
                bitrate: 0,
                ext,
            })
        }
        _ => None,
    }
}

fn pick_fx_variant(item: &Value, preferred_quality: &str) -> Option<(String, u64, u32, u32)> {
    let variants = item.get("variants")?.as_array()?;
    let mut mp4s: Vec<(String, u64, u32, u32)> = variants
        .iter()
        .filter(|v| {
            let ct = v.get("content_type").and_then(|x| x.as_str()).unwrap_or("");
            let url = v.get("url").and_then(|x| x.as_str()).unwrap_or("");
            ct.contains("mp4") || url.contains(".mp4")
        })
        .filter_map(|v| {
            let url = v.get("url").and_then(|x| x.as_str())?.to_string();
            let bitrate = v.get("bitrate").and_then(|x| x.as_u64()).unwrap_or(0);
            let (w, h) = parse_resolution_from_url(&url);
            Some((url, bitrate, w, h))
        })
        .collect();

    if mp4s.is_empty() {
        return None;
    }
    mp4s.sort_by_key(|x| (x.1, x.2 * x.3));

    match preferred_quality {
        "720p" => mp4s
            .iter()
            .rev()
            .find(|x| x.3 == 0 || x.3.min(x.2) <= 720)
            .cloned()
            .or_else(|| mp4s.first().cloned()),
        "480p" => mp4s
            .iter()
            .rev()
            .find(|x| x.3 == 0 || x.3.min(x.2) <= 480)
            .cloned()
            .or_else(|| mp4s.first().cloned()),
        _ => mp4s.last().cloned(),
    }
}

async fn parse_via_vxtwitter(
    client: &Client,
    tweet_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let base = normalize_base_url(&settings.vx_api_base, DEFAULT_VX_API);
    let api_url = format!("{base}/Twitter/status/{tweet_id}");
    let resp = client
        .get(&api_url)
        .header("User-Agent", "PrismX/1.0")
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let json: Value = resp.json().await?;
    let author = json
        .get("user_screen_name")
        .and_then(|v| v.as_str())
        .unwrap_or("unknown")
        .to_string();
    let text_preview = truncate_preview(json.get("text").and_then(|v| v.as_str()));

    let mut media_list = Vec::new();
    if let Some(items) = json.get("media_extended").and_then(|v| v.as_array()) {
        for item in items {
            let mtype = item.get("type").and_then(|v| v.as_str()).unwrap_or("");
            let raw_url = item.get("url").and_then(|v| v.as_str()).unwrap_or("");
            if raw_url.is_empty() {
                continue;
            }
            let thumb = item
                .get("thumbnail_url")
                .and_then(|v| v.as_str())
                .unwrap_or(raw_url)
                .to_string();
            let w = item
                .pointer("/size/width")
                .and_then(|v| v.as_u64())
                .unwrap_or(0) as u32;
            let h = item
                .pointer("/size/height")
                .and_then(|v| v.as_u64())
                .unwrap_or(0) as u32;

            match mtype {
                "video" => media_list.push(ParsedMedia {
                    kind: MediaKind::Video,
                    url: raw_url.to_string(),
                    thumb_url: thumb,
                    width: w,
                    height: h,
                    bitrate: 0,
                    ext: "mp4".to_string(),
                }),
                "gif" if settings.download_gifs => media_list.push(ParsedMedia {
                    kind: MediaKind::Gif,
                    url: raw_url.to_string(),
                    thumb_url: thumb,
                    width: w,
                    height: h,
                    bitrate: 0,
                    ext: "mp4".to_string(),
                }),
                "image" if settings.download_images => {
                    let url = prefer_orig_image(raw_url);
                    let ext = guess_image_ext(&url);
                    media_list.push(ParsedMedia {
                        kind: MediaKind::Image,
                        url,
                        thumb_url: thumb,
                        width: w,
                        height: h,
                        bitrate: 0,
                        ext,
                    });
                }
                _ => {}
            }
        }
    }

    Ok(ParsedTweet {
        tweet_id: tweet_id.to_string(),
        author,
        text_preview,
        media: media_list,
    })
}

async fn parse_via_syndication(
    client: &Client,
    tweet_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let token = compute_syndication_token(tweet_id);
    let url = format!("https://cdn.syndication.twimg.com/tweet-result?id={tweet_id}&token={token}");
    let resp = client
        .get(&url)
        .header("User-Agent", "Mozilla/5.0")
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}", resp.status()));
    }
    let json: Value = resp.json().await?;
    let author = json
        .pointer("/user/screen_name")
        .and_then(|v| v.as_str())
        .unwrap_or("unknown")
        .to_string();
    let text_preview = truncate_preview(json.get("text").and_then(|v| v.as_str()));

    let mut media_list = Vec::new();
    if let Some(details) = json.get("mediaDetails").and_then(|v| v.as_array()) {
        collect_twitter_media_details(details, settings, &mut media_list);
    }

    Ok(ParsedTweet {
        tweet_id: tweet_id.to_string(),
        author,
        text_preview,
        media: media_list,
    })
}

fn compute_syndication_token(tweet_id: &str) -> String {
    let id_num: f64 = tweet_id.parse().unwrap_or(0.0);
    let raw = (id_num / 1e15) * std::f64::consts::PI;
    // Match X embed widget token: ((id / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, '')
    let mut integer_part = raw.trunc() as u64;
    let mut frac_part = raw.fract();
    let chars = b"0123456789abcdefghijklmnopqrstuvwxyz";
    let mut out = String::new();

    if integer_part > 0 {
        let mut digits = Vec::new();
        while integer_part > 0 {
            digits.push(chars[(integer_part % 36) as usize] as char);
            integer_part /= 36;
        }
        digits.reverse();
        for c in digits {
            if c != '0' {
                out.push(c);
            }
        }
    }
    for _ in 0..12 {
        frac_part *= 36.0;
        let d = frac_part.trunc() as usize;
        frac_part -= d as f64;
        if d > 0 && d < 36 {
            out.push(chars[d] as char);
        }
    }
    if out.is_empty() {
        "1".to_string()
    } else {
        out
    }
}

fn parse_resolution_from_url(url: &str) -> (u32, u32) {
    if let Some(caps) = RES_RE.captures(url) {
        let w = caps.get(1).and_then(|m| m.as_str().parse().ok()).unwrap_or(0);
        let h = caps.get(2).and_then(|m| m.as_str().parse().ok()).unwrap_or(0);
        return (w, h);
    }
    (0, 0)
}

pub(crate) fn truncate_preview(text: Option<&str>) -> String {
    text.unwrap_or("").chars().take(120).collect()
}

fn make_image_media(raw_url: &str, thumb_url: String) -> ParsedMedia {
    let url = prefer_orig_image(raw_url);
    let ext = guess_image_ext(&url);
    ParsedMedia {
        kind: MediaKind::Image,
        url,
        thumb_url,
        width: 0,
        height: 0,
        bitrate: 0,
        ext,
    }
}

fn prefer_orig_image(raw: &str) -> String {
    if raw.contains("pbs.twimg.com/media/") && !raw.contains("name=") {
        if raw.contains('?') {
            format!("{raw}&name=orig")
        } else {
            format!("{raw}?name=orig")
        }
    } else {
        raw.to_string()
    }
}

pub(crate) fn guess_image_ext(url: &str) -> String {
    let lower = url.to_lowercase();
    if lower.contains("format=png") || lower.ends_with(".png") {
        "png".to_string()
    } else if lower.contains("format=webp") || lower.ends_with(".webp") {
        "webp".to_string()
    } else {
        "jpg".to_string()
    }
}

fn normalize_base_url(custom: &str, default_base: &str) -> String {
    let trimmed = custom.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        return default_base.to_string();
    }
    if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        trimmed.to_string()
    } else {
        format!("https://{trimmed}")
    }
}

fn derive_web_base(api_base: &str) -> String {
    let normalized = api_base.trim().trim_end_matches('/');
    normalized
        .replace("://api.", "://")
        .to_string()
}

fn extract_ct0(cookie: &str) -> Option<String> {
    for part in cookie.split(';') {
        let trimmed = part.trim();
        if let Some(val) = trimmed.strip_prefix("ct0=") {
            let v = val.trim();
            if !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    None
}

async fn parse_via_graphql(
    client: &Client,
    tweet_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let cookie = settings.x_cookie.trim();
    if cookie.is_empty() {
        return Err(anyhow!("未配置 X Cookie"));
    }
    let ct0 = extract_ct0(cookie)
        .ok_or_else(|| anyhow!("X Cookie 中缺少 ct0 字段"))?;
    let query_id = {
        let q = settings.graphql_query_id.trim();
        if q.is_empty() {
            DEFAULT_GRAPHQL_QUERY_ID
        } else {
            q
        }
    };

    let endpoint = format!("https://x.com/i/api/graphql/{query_id}/TweetResultByRestId");
    let variables = serde_json::json!({
        "tweetId": tweet_id,
        "withCommunity": false,
        "includePromotedContent": false,
        "withVoice": false,
    })
    .to_string();
    let features = serde_json::json!({
        "creator_subscriptions_tweet_preview_api_enabled": true,
        "tweetypie_unmention_optimization_enabled": true,
        "responsive_web_edit_tweet_api_enabled": true,
        "graphql_is_translatable_rweb_tweet_is_translatable_enabled": true,
        "view_counts_everywhere_api_enabled": true,
        "longform_notetweets_consumption_enabled": true,
        "responsive_web_twitter_article_tweet_consumption_enabled": false,
        "tweet_awards_web_tipping_enabled": false,
        "freedom_of_speech_not_reach_fetch_enabled": true,
        "standardized_nudges_misinfo": true,
        "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled": true,
        "longform_notetweets_rich_text_read_enabled": true,
        "longform_notetweets_inline_media_enabled": true,
        "responsive_web_graphql_exclude_directive_enabled": true,
        "verified_phone_label_enabled": false,
        "responsive_web_media_download_video_enabled": false,
        "responsive_web_graphql_skip_user_profile_image_extensions_enabled": false,
        "responsive_web_graphql_timeline_navigation_enabled": true,
        "responsive_web_enhance_cards_enabled": false,
    })
    .to_string();
    let field_toggles = serde_json::json!({
        "withArticleRichContentState": false,
    })
    .to_string();

    let resp = client
        .get(&endpoint)
        .query(&[
            ("variables", variables.as_str()),
            ("features", features.as_str()),
            ("fieldToggles", field_toggles.as_str()),
        ])
        .header("Authorization", format!("Bearer {X_WEB_BEARER}"))
        .header("Cookie", cookie)
        .header("x-csrf-token", &ct0)
        .header("x-twitter-auth-type", "OAuth2Session")
        .header("x-twitter-active-user", "yes")
        .header("Referer", "https://x.com/")
        .header(
            "User-Agent",
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        )
        .send()
        .await?;

    if !resp.status().is_success() {
        return Err(anyhow!("HTTP {}（可尝试在设置更新 queryId 或 Cookie）", resp.status()));
    }

    let json: Value = resp.json().await?;
    let mut result = json
        .pointer("/data/tweetResult/result")
        .ok_or_else(|| anyhow!("missing tweetResult.result"))?;

    // Handle TweetWithVisibilityResults wrapper & TweetUnavailable
    if let Some(inner) = result.get("tweet") {
        result = inner;
    }
    if result.get("__typename").and_then(|v| v.as_str()) == Some("TweetUnavailable") {
        let reason = result
            .get("reason")
            .and_then(|v| v.as_str())
            .unwrap_or("TweetUnavailable");
        return Err(anyhow!("推文不可用 ({reason})"));
    }

    let author = result
        .pointer("/core/user_results/result/legacy/screen_name")
        .or_else(|| result.pointer("/core/user_results/result/core/screen_name"))
        .and_then(|v| v.as_str())
        .unwrap_or("unknown")
        .to_string();
    let legacy = result
        .get("legacy")
        .ok_or_else(|| anyhow!("missing legacy field"))?;
    let text_preview = truncate_preview(legacy.get("full_text").and_then(|v| v.as_str()));

    let mut media_list = Vec::new();
    if let Some(items) = legacy
        .pointer("/extended_entities/media")
        .and_then(|v| v.as_array())
    {
        collect_twitter_media_details(items, settings, &mut media_list);
    }

    Ok(ParsedTweet {
        tweet_id: tweet_id.to_string(),
        author,
        text_preview,
        media: media_list,
    })
}

fn collect_twitter_media_details(
    items: &[Value],
    settings: &AppSettings,
    out: &mut Vec<ParsedMedia>,
) {
    for item in items {
        let mtype = item.get("type").and_then(|v| v.as_str()).unwrap_or("");
        let thumb = item
            .get("media_url_https")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        match mtype {
            "video" | "animated_gif" => {
                if mtype == "animated_gif" && !settings.download_gifs {
                    continue;
                }
                if let Some(video_info) = item.get("video_info") {
                    if let Some(selected) =
                        pick_fx_variant(video_info, &settings.preferred_quality)
                    {
                        out.push(ParsedMedia {
                            kind: if mtype == "animated_gif" {
                                MediaKind::Gif
                            } else {
                                MediaKind::Video
                            },
                            url: selected.0,
                            thumb_url: thumb,
                            width: selected.2,
                            height: selected.3,
                            bitrate: selected.1,
                            ext: "mp4".to_string(),
                        });
                    }
                }
            }
            "photo" if settings.download_images && !thumb.is_empty() => {
                out.push(make_image_media(&thumb, thumb.clone()));
            }
            _ => {}
        }
    }
}

async fn parse_via_html_meta(
    client: &Client,
    tweet_id: &str,
    settings: &AppSettings,
) -> Result<ParsedTweet> {
    let fx_web = derive_web_base(&normalize_base_url(&settings.fx_api_base, DEFAULT_FX_API));
    let vx_web = derive_web_base(&normalize_base_url(&settings.vx_api_base, DEFAULT_VX_API));
    let mut candidates = vec![format!("{fx_web}/status/{tweet_id}")];
    if vx_web != fx_web {
        candidates.push(format!("{vx_web}/Twitter/status/{tweet_id}"));
    }

    let mut last_err = anyhow!("未找到可用 HTML Meta");
    for page_url in candidates {
        let resp = match client
            .get(&page_url)
            .header("User-Agent", "TelegramBot (like TwitterBot)")
            .send()
            .await
        {
            Ok(r) if r.status().is_success() => r,
            Ok(r) => {
                last_err = anyhow!("{page_url}: HTTP {}", r.status());
                continue;
            }
            Err(e) => {
                last_err = anyhow!("{page_url}: {e}");
                continue;
            }
        };

        let html = match resp.text().await {
            Ok(t) => t,
            Err(e) => {
                last_err = anyhow!("{e}");
                continue;
            }
        };

        if let Some(parsed) = parse_meta_tags(&html, tweet_id, settings) {
            if !parsed.media.is_empty() {
                return Ok(parsed);
            }
        }
    }
    Err(last_err)
}

fn parse_meta_tags(html: &str, tweet_id: &str, settings: &AppSettings) -> Option<ParsedTweet> {
    let mut video_urls: Vec<String> = Vec::new();
    let mut image_urls: Vec<String> = Vec::new();
    let mut author = "unknown".to_string();
    let mut text_preview = String::new();

    let mut handle_tag = |raw_key: &str, raw_val: &str| {
        let key = raw_key.trim().to_ascii_lowercase();
        let val = html_unescape(raw_val.trim());
        if val.is_empty() {
            return;
        }
        match key.as_str() {
            "og:video" | "og:video:secure_url" | "og:video:url" | "twitter:player:stream" => {
                if (val.contains(".mp4") || val.contains("video.twimg.com"))
                    && !video_urls.contains(&val)
                {
                    video_urls.push(val);
                }
            }
            "og:image" | "og:image:secure_url" | "twitter:image" | "twitter:image:src" => {
                if !val.contains("profile_images")
                    && !val.contains("emoji")
                    && !image_urls.contains(&val)
                {
                    image_urls.push(val);
                }
            }
            "og:title" => {
                if let Some(pos) = val.find("(@") {
                    let rest = &val[pos + 2..];
                    if let Some(end) = rest.find(')') {
                        let name = rest[..end].trim();
                        if !name.is_empty() {
                            author = name.to_string();
                        }
                    }
                }
            }
            "og:description" | "description" if text_preview.is_empty() => {
                text_preview = val.chars().take(120).collect();
            }
            _ => {}
        }
    };

    for cap in META_PROP_CONTENT_RE.captures_iter(html) {
        if let (Some(k), Some(v)) = (cap.get(1), cap.get(2)) {
            handle_tag(k.as_str(), v.as_str());
        }
    }
    for cap in META_CONTENT_PROP_RE.captures_iter(html) {
        if let (Some(v), Some(k)) = (cap.get(1), cap.get(2)) {
            handle_tag(k.as_str(), v.as_str());
        }
    }

    let mut media = Vec::new();
    let thumb = image_urls.first().cloned().unwrap_or_default();
    if !video_urls.is_empty() {
        for v in video_urls {
            media.push(ParsedMedia {
                kind: MediaKind::Video,
                url: v,
                thumb_url: thumb.clone(),
                width: 0,
                height: 0,
                bitrate: 0,
                ext: "mp4".to_string(),
            });
        }
    } else if settings.download_images {
        for img in image_urls {
            let url = prefer_orig_image(&img);
            let ext = guess_image_ext(&url);
            media.push(ParsedMedia {
                kind: MediaKind::Image,
                url,
                thumb_url: img,
                width: 0,
                height: 0,
                bitrate: 0,
                ext,
            });
        }
    }

    if media.is_empty() {
        return None;
    }

    Some(ParsedTweet {
        tweet_id: tweet_id.to_string(),
        author,
        text_preview,
        media,
    })
}

pub(crate) fn html_unescape(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#x27;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_x_and_short_urls() {
        assert_eq!(
            extract_x_url("看这个 https://t.co/abc123 https://x.com/user_1/status/1890123456789?s=20"),
            Some("https://x.com/user_1/status/1890123456789".to_string())
        );
        assert_eq!(
            extract_x_url("https://x.com/i/web/status/1890123456789"),
            Some("https://x.com/i/web/status/1890123456789".to_string())
        );
        assert_eq!(
            extract_tweet_id("https://x.com/i/web/status/1890123456789"),
            Some("1890123456789".to_string())
        );
        assert_eq!(
            extract_x_url("分享 https://t.co/xyz987"),
            Some("https://t.co/xyz987".to_string())
        );
    }

    #[test]
    fn variant_selection_respects_quality() {
        let item = serde_json::json!({
            "variants": [
                {"content_type": "video/mp4", "bitrate": 600000, "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/480x854/a.mp4"},
                {"content_type": "video/mp4", "bitrate": 950000, "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/720x1280/b.mp4"},
                {"content_type": "video/mp4", "bitrate": 2176000, "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/1080x1920/c.mp4"}
            ]
        });
        assert!(pick_fx_variant(&item, "480p").unwrap().0.contains("480x854"));
        assert!(pick_fx_variant(&item, "720p").unwrap().0.contains("720x1280"));
        assert!(pick_fx_variant(&item, "best").unwrap().0.contains("1080x1920"));
    }
}
