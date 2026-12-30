package media

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Big Buck Bunny, published by Blender. Only use this probe's own
// anonymous watch response. Never import cookies or retain player data.
const videoID = "aqz-KE-bpKQ"
const ytOrigin = "https://www.youtube.com"

var streamField = regexp.MustCompile(`"streamingData"\s*:\s*`)
var guestField = regexp.MustCompile(`"VISITOR_DATA"\s*:\s*("[^"]{1,1000}")`)

func discoverVideo(ctx context.Context, family string, compareVideo bool) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	network := "tcp4"
	if family == "ip6" {
		network = "tcp6"
	}
	tr := &http.Transport{MaxResponseHeaderBytes: 32768, DialContext: func(c context.Context, _, addr string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(c, network, addr)
	}}
	defer tr.CloseIdleConnections()
	return playerLink(ctx, tr, compareVideo)
}

func playerLink(ctx context.Context, tr http.RoundTripper, compareVideo bool) (string, error) {
	watch, _ := http.NewRequestWithContext(ctx, "GET", ytOrigin+"/watch?v="+videoID, nil)
	page, err := readPlayer(tr, watch, 3<<20)
	if err != nil {
		return "", err
	}
	if direct, err := resource(page, "video", compareVideo); err == nil {
		return direct, nil
	}
	match := guestField.FindSubmatch(page)
	var guest string
	if len(match) != 2 || json.Unmarshal(match[1], &guest) != nil || guest == "" {
		return "", ErrResource
	}
	// The JS-free player profile used by yt-dlp. Only accept direct media URLs.
	const agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
	client := map[string]string{"clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "userAgent": agent, "osName": "visionOS", "osVersion": "26.5.23O471", "hl": "en"}
	data, _ := json.Marshal(map[string]any{"context": map[string]any{"client": client}, "videoId": videoID})
	req, _ := http.NewRequestWithContext(ctx, "POST", ytOrigin+"/youtubei/v1/player?prettyPrint=false", bytes.NewReader(data))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Origin", ytOrigin)
	req.Header.Set("X-YouTube-Client-Name", "101")
	req.Header.Set("X-YouTube-Client-Version", client["clientVersion"])
	req.Header.Set("User-Agent", agent)
	req.Header.Set("X-Goog-Visitor-Id", guest)
	raw, err := readPlayer(tr, req, 1<<20)
	if err != nil {
		return "", err
	}
	var info struct {
		StreamingData     videoStreams
		PlayabilityStatus struct{ Status string }
		VideoDetails      struct{ VideoID string }
	}
	if json.Unmarshal(raw, &info) != nil || info.PlayabilityStatus.Status != "OK" || info.VideoDetails.VideoID != videoID {
		return "", ErrResource
	}
	return info.StreamingData.pick(compareVideo)
}

func readPlayer(tr http.RoundTripper, req *http.Request, max int64) ([]byte, error) {
	res, e := tr.RoundTrip(req)
	if e != nil {
		return nil, ErrResource
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return nil, ErrResource
	}
	b, e := io.ReadAll(io.LimitReader(res.Body, max+1))
	if e != nil || int64(len(b)) > max {
		return nil, ErrResource
	}
	return b, nil
}

func validVideoURL(u *url.URL) bool {
	if u == nil || u.Scheme != "https" || u.User != nil || u.Host != u.Hostname() || u.Fragment != "" || u.EscapedPath() != "/videoplayback" {
		return false
	}
	host, ok := strings.CutSuffix(u.Hostname(), ".googlevideo.com")
	if !ok || host == "" || strings.Contains(host, "..") || strings.HasPrefix(host, ".") || strings.HasSuffix(host, ".") {
		return false
	}
	if exp := u.Query().Get("expire"); exp != "" {
		until, e := strconv.ParseInt(exp, 10, 64)
		if e != nil || until <= time.Now().Add(5*time.Minute).Unix() {
			return false
		}
	}
	return true
}

type videoFormat struct {
	URL, MimeType           string
	Itag                    int
	AverageBitrate, Bitrate int64
}
type videoStreams struct{ Formats, AdaptiveFormats []videoFormat }

// Short checks prefer 480p MP4. Its delivery can be paced too slowly
// for a sustained TCP comparison, so use the highest advertised rate
// for that sweep. Keep the same object for all candidates.
func (s videoStreams) pick(compareVideo bool) (string, error) {
	best := ""
	rank := 0
	var bestRate int64
	for _, formats := range [][]videoFormat{s.AdaptiveFormats, s.Formats} {
		for _, f := range formats {
			mime, _, _ := strings.Cut(f.MimeType, ";")
			if (mime != "video/mp4" && mime != "video/webm") || len(f.URL) > 8192 || f.URL == "" {
				continue
			}
			u, e := url.Parse(f.URL)
			if e != nil || !validVideoURL(u) {
				continue
			}
			score := 1
			if mime == "video/mp4" {
				score = 2
			}
			if f.Itag == 135 {
				score = 3
			}
			if f.Itag == 397 {
				score = 4
			}
			var rate int64
			if compareVideo {
				rate = f.AverageBitrate
				if rate <= 0 {
					rate = max(f.Bitrate, 0)
				}
			}
			if rate > bestRate || rate == bestRate && score > rank {
				bestRate = rate
				rank = score
				best = f.URL
			}
		}
	}
	if best == "" {
		return "", ErrResource
	}
	return best, nil
}

// A player redirect is not evidence for or against a strategy. Never pass
// Location to the transport. Rediscover a public URL from the original player.
func (r Result) VideoUnavailable() bool {
	switch r.Status {
	case 301, 302, 303, 307, 308, 403, 410:
		return true
	}
	return false
}
