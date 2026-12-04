import AppKit
import CoreLocation

/// Finds where this Mac is, once, when the weather tile's location button is pressed. macOS asks for permission the first time
/// (Perch never asks otherwise, and never reads the location in the background).
@MainActor
final class LocationFetcher: NSObject, CLLocationManagerDelegate {
    struct Found { var name: String; var latitude: Double; var longitude: Double }
    enum Failure: Error { case denied, failed, timedOut }

    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        // A city is all the weather needs: kilometre accuracy is quicker and lighter than a precise fix.
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// The place this Mac is in and its name (the name comes from Apple's reverse geocoder, which is sent the coordinates).
    func current() async throws -> Found {
        let location = try await fix()
        return Found(name: await Self.placeName(for: location),
                     latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    private func fix() async throws -> CLLocation {
        guard waiting == nil else { throw Failure.failed }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted { throw Failure.denied }
        // The permission prompt needs Perch in front.
        NSApp.activate(ignoringOtherApps: true)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            self?.finish(.failure(Failure.timedOut))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { c in
            waiting = c
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        guard let c = waiting else { return }
        waiting = nil
        c.resume(with: result)
    }

    private static func placeName(for location: CLLocation) async -> String {
        let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        return mark?.locality ?? mark?.subAdministrativeArea ?? mark?.administrativeArea ?? mark?.name ?? "Current location"
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.waiting != nil else { return }
            switch status {
            case .notDetermined: break
            case .denied, .restricted: self.finish(.failure(Failure.denied))
            default: manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.finish(.success(last)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in self.finish(.failure(denied ? Failure.denied : Failure.failed)) }
    }
}
