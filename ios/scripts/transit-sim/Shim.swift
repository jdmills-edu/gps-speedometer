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
    public init(coordinate: CLLocationCoordinate2D, timestamp: Date, accuracy: Double = 10) {
        self.coordinate = coordinate; self.timestamp = timestamp; self.horizontalAccuracy = accuracy
    }
}

public protocol ObservableObject: AnyObject {}

@propertyWrapper public struct Published<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
