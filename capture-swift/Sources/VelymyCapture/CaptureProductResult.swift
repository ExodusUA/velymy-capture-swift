import Foundation

public enum CaptureProductResult: Codable, Sendable {
  case completed(CaptureRecognizedProduct)
  case failed(id: UUID, error: Failure)

  public struct Failure: Codable, Sendable {
    public enum Code: String, Codable, Sendable { case productRecognitionFailed = "PRODUCT_RECOGNITION_FAILED" }
    public let code: Code
  }

  private enum CodingKeys: String, CodingKey { case id, status, error }
  private enum Status: String, Codable { case completed, failed }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    switch try values.decode(Status.self, forKey: .status) {
    case .completed:
      self = .completed(try CaptureRecognizedProduct(from: decoder))
    case .failed:
      self = .failed(id: try values.decode(UUID.self, forKey: .id), error: try values.decode(Failure.self, forKey: .error))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .completed(let product):
      try values.encode(Status.completed, forKey: .status)
      try product.encode(to: encoder)
    case .failed(let id, let failure):
      try values.encode(Status.failed, forKey: .status)
      try values.encode(id, forKey: .id)
      try values.encode(failure, forKey: .error)
    }
  }
}

public struct CaptureRecognizedProduct: Codable, Sendable {
  public struct Product: Codable, Sendable {
    public enum Condition: String, Codable, Sendable {
      case new, good, fair
      case likeNew = "like_new"
    }

    public let category: String?
    public let categoryId: String?
    public let brand: String?
    public let model: String?
    public let variant: String?
    public let condition: Condition?
  }

  public struct Attribute: Codable, Sendable {
    public enum Value: Codable, Sendable {
      case text(String), number(Double), boolean(Bool), null

      public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else if let boolean = try? value.decode(Bool.self) { self = .boolean(boolean) }
        else { self = .number(try value.decode(Double.self)) }
      }

      public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text): try value.encode(text)
        case .number(let number): try value.encode(number)
        case .boolean(let boolean): try value.encode(boolean)
        case .null: try value.encodeNil()
        }
      }
    }

    public let name: String
    public let value: Value
    public let evidence: String?
  }

  public struct Price: Codable, Sendable {
    public let amount: Double?
    public let currency: String?
  }

  public let id: UUID
  public let product: Product
  public let attributes: [Attribute]
  public let defects: [String]
  public let title: String?
  public let description: String?
  public let suggestedPrice: Price
  public let transcript: String?
  public let media: [CaptureMediaReference]
  public let coverMediaId: UUID?
  public let warnings: [String]
}

public struct CaptureMediaReference: Codable, Sendable {
  public let id: UUID
  public let position: Int?
  public let isCover: Bool?
}

public struct CaptureRecognitionMedia: Decodable, Sendable {
  public let reference: CaptureMediaReference
  public let readUrl: URL
  public let expiresAt: Date

  private enum CodingKeys: String, CodingKey { case readUrl, expiresAt }

  public init(from decoder: Decoder) throws {
    reference = try CaptureMediaReference(from: decoder)
    let values = try decoder.container(keyedBy: CodingKeys.self)
    readUrl = try CaptureWire.httpURL(values.decode(URL.self, forKey: .readUrl))
    expiresAt = try values.decode(Date.self, forKey: .expiresAt)
  }
}
