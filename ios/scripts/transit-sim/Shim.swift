import Foundation

public struct CLLocationCoordinate2D {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
}

public class CLLocation {
    public let coordinate: CLLocationCoordinate2D
    public let timestamp: Date
    public let horizontalAccuracy: Double
    /// m/s; −1 when the fix has none (as CoreLocation).
    public let speed: Double
    public init(coordinate: CLLocationCoordinate2D, timestamp: Date, accuracy: Double = 10, speed: Double = 0) {
        self.coordinate = coordinate; self.timestamp = timestamp; self.horizontalAccuracy = accuracy; self.speed = speed
    }
}

public protocol ObservableObject: AnyObject {}

@propertyWrapper public struct Published<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
