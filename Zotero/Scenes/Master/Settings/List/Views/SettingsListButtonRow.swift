//
//  SettingsListButtonRow.swift
//  Zotero
//
//  Created by Michal Rentka on 14.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

struct SettingsListButtonRow: View {
    let text: String
    let detailText: String?
    let enabled: Bool

    var body: some View {
        HStack {
            Text(self.text)
                .foregroundStyle(Color(self.textColor))

            Spacer()

            if let text = self.detailText {
                Text(text)
                    .foregroundStyle(Color(UIColor.systemGray))
            }

            Image(systemName: "chevron.right")
                .foregroundStyle(Color(UIColor.systemGray))
                .font(.body.weight(.semibold))
                .imageScale(.small)
                .opacity(0.7)
        }
    }

    private var textColor: UIColor {
        if !self.enabled {
            return .systemGray
        }
        return UIColor.label
    }
}

struct SettingsListButtonRow_Previews: PreviewProvider {
    static var previews: some View {
        SettingsListButtonRow(text: "Test", detailText: nil, enabled: true)
    }
}
