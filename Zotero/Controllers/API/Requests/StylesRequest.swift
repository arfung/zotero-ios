//
//  StylesRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 20.05.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

struct StylesRequest: ApiResponseRequest {
    typealias Response = RemoteStylesResponse

    var endpoint: ApiEndpoint {
        return .other(URL(string: "https://www.zotero.org/styles-files/styles.json")!)
    }

    var httpMethod: ApiHttpMethod {
        return .get
    }

    var parameters: [String: Any]? {
        return nil
    }

    var encoding: ApiParameterEncoding {
        return .url
    }

    var headers: [String: String]? {
        return nil
    }
}

/// The sample citations and bibliography that zotero.org's style repository shows for a style.
struct StylePreviewRequest: ApiResponseRequest {
    typealias Response = RemoteStylePreviewResponse

    let style: RemoteStyle

    var endpoint: ApiEndpoint {
        let folder = style.dependent ? "combined/dependent" : "combined"
        return .other(URL(string: "https://www.zotero.org/styles-files/previews/\(folder)/\(style.name).json")!)
    }

    var httpMethod: ApiHttpMethod {
        return .get
    }

    var parameters: [String: Any]? {
        return nil
    }

    var encoding: ApiParameterEncoding {
        return .url
    }

    var headers: [String: String]? {
        return nil
    }
}
