//
//  UpdatesRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 11/03/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct UpdatesRequest: ApiRequest {
    let libraryId: LibraryIdentifier
    let userId: Int
    let objectType: SyncObject
    let params: [[String: Any]]
    let version: Int?

    var endpoint: ApiEndpoint {
        return .zotero(path: "\(self.libraryId.apiPath(userId: self.userId))/\(self.objectType.apiPath)")
    }

    var httpMethod: ApiHttpMethod {
        return .post
    }

    var encoding: ApiParameterEncoding {
        switch self.objectType {
        case .settings:
            // Settings don't support batched writes, they send single json.
            return .json

        default:
            return .array
        }
    }

    var parameters: [String: Any]? {
        switch self.objectType {
        case .settings:
            // Settings are written as one JSON object whose keys are the settings, so the parameters of every changed setting are merged.
            return self.params.reduce(into: [String: Any]()) { result, params in
                result.merge(params, uniquingKeysWith: { _, new in new })
            }

        default:
            return self.params.asParameters()
        }
    }

    var headers: [String: String]? {
        return self.version.flatMap { ["If-Unmodified-Since-Version": $0.description] }
    }
}
