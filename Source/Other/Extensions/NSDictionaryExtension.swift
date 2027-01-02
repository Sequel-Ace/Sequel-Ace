//
//  NSDictionaryExtension.swift
//  Sequel Ace
//
//  Created by Jakub Kašpar on 21.10.2022.
//  Copyright © 2022 Sequel-Ace. All rights reserved.
//

import Foundation

@objc extension NSDictionary {
    var tableContentColumnHeaderAttributedString: NSAttributedString {
        return tableContentColumnHeaderAttributedString(columnTypesVisible: true)
    }

    @objc(tableContentColumnHeaderAttributedStringWithColumnTypesVisible:)
    func tableContentColumnHeaderAttributedString(columnTypesVisible: Bool) -> NSAttributedString {
        guard let columnName: String = value(forKey: "name") as? String else {
            return NSAttributedString(string: "")
        }
        return SAColumnHeaderAttributedString.make(
            columnName: columnName,
            columnType: value(forKey: "type") as? String,
            tableFont: UserDefaults.getFont(),
            columnTypesVisible: columnTypesVisible
        )
    }
}

extension SPProcessListController {
    @objc(_serializedProcessRow:includeProgress:)
    class func serializedProcessRow(_ process: NSDictionary, includeProgress: Bool) -> String {
        return SPProcessListRowSerializer.serializedProcessRow(process, includeProgress: includeProgress)
    }
}
