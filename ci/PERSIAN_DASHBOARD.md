# Main dashboard and glass view

The full light RTL dashboard is now the application home route. The previous WeatherHomeScreen remains accessible from Settings > نمای شیشه‌ای, including its original tabs, animations and dark theme. The old floating shortcut is no longer added.

Location: foreground high-accuracy GPS, initial permission request, refresh on launch and on resume (throttled), manual refresh, reverse geocoding through the device service, locality/region/country and optional neighborhood/street, original requested coordinates, reported approximate GPS accuracy, explicit stored/manual location labels. If the OS cannot resolve a name the coordinates remain visible; no invented city. Manual selection is respected by the glass location service. Existing background refresh still uses the original weather cache.

CI analysis, unit tests and APK build are required; actual GPS and reverse geocoding must be tested on a device. No additional permissions or provider dependencies were added.
