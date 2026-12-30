package desktop

import (
	"context"
	"net/http"
	"sort"
	"strconv"
	"strings"
)

// The tray's Country submenu: Recommended, Fastest, then every location by
// name with its last measured delay. Choosing one sets proxy.country through
// the local API (POST /api/location), the same as the app's server list.

// Country keys that are not a country: Mozilla's recommended location
// (empty proxy.country) and the lowest delay.
const (
	trayCountryRecommended = ""
	trayCountryFastest     = "fastest"
)

// trayLocation is one location as GET /api/locations lists it.
type trayLocation struct {
	Code        string `json:"code"`
	Name        string `json:"name"`
	Recommended bool   `json:"recommended"`
	PingMS      int64  `json:"ping_ms"`
}

// trayCountryItem is one item of the submenu: key is what POST
// /api/location takes, label what the menu shows.
type trayCountryItem struct {
	Key, Label string
}

// trayCountryItems lists the submenu's items: the two automatic choices,
// then the countries by name (each once, Mozilla's REC entry left out, as it
// is Recommended), "Germany · 45 ms" when measured.
func trayCountryItems(locs []trayLocation) []trayCountryItem {
	items := []trayCountryItem{
		{trayCountryRecommended, "Recommended"},
		{trayCountryFastest, "Fastest"},
	}
	seen := map[string]bool{}
	var countries []trayCountryItem
	for _, l := range locs {
		code := strings.ToUpper(strings.TrimSpace(l.Code))
		if code == "" || code == "REC" || seen[code] {
			continue
		}
		seen[code] = true
		name := strings.TrimSpace(l.Name)
		if name == "" {
			name = code
		}
		label := name
		if l.PingMS > 0 {
			label += " · " + strconv.FormatInt(l.PingMS, 10) + " ms"
		}
		countries = append(countries, trayCountryItem{Key: code, Label: label})
	}
	sort.SliceStable(countries, func(i, j int) bool {
		return strings.ToLower(countries[i].Label) < strings.ToLower(countries[j].Label)
	})
	return append(items, countries...)
}

// trayCountryKey is the item proxy.country selects: the empty
// recommended, fastest, or a country code in upper case.
func trayCountryKey(country string) string {
	c := strings.TrimSpace(country)
	switch {
	case c == "", strings.EqualFold(c, "REC"), strings.EqualFold(c, "recommended"):
		return trayCountryRecommended
	case strings.EqualFold(c, trayCountryFastest):
		return trayCountryFastest
	}
	return strings.ToUpper(c)
}

// countryAPI is the part of the local API the submenu uses.
type countryAPI interface {
	Do(ctx context.Context, method, path string, body, out any) error
}

// fetchTrayCountries reads the locations and the chosen one.
func fetchTrayCountries(ctx context.Context, api countryAPI) ([]trayCountryItem, string, error) {
	var list struct {
		Locations []trayLocation `json:"locations"`
	}
	if err := api.Do(ctx, http.MethodGet, "/api/locations", nil, &list); err != nil {
		return nil, "", err
	}
	var settings struct {
		Config struct {
			Proxy struct {
				Country string `json:"country"`
			} `json:"proxy"`
		} `json:"config"`
	}
	if err := api.Do(ctx, http.MethodGet, "/api/settings", nil, &settings); err != nil {
		return nil, "", err
	}
	return trayCountryItems(list.Locations), trayCountryKey(settings.Config.Proxy.Country), nil
}

// chooseTrayCountry sets the location; the proxy restarts on it.
func chooseTrayCountry(ctx context.Context, api countryAPI, key string) error {
	return api.Do(ctx, http.MethodPost, "/api/location", map[string]string{"country": key}, nil)
}
