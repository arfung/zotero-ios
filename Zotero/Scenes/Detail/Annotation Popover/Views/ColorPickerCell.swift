//
//  ColorPickerCell.swift
//  Zotero
//
//  Created by Michal Rentka on 27.11.2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

final class ColorPickerCell: RxTableViewCell {
    let colorChange: PublishSubject<String>

    private static let colorPickerInset: CGFloat = 5
    private var colorPicker: ColorPickerStackView?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        colorChange = PublishSubject()
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
        selectionStyle = .none
        accessibilityLabel = L10n.Accessibility.Pdf.colorPicker

        func setup() {
            let hexColors = AnnotationsConfig.allColors
            let colorPicker = ColorPickerStackView(
                hexColors: hexColors,
                columnsDistribution: .fitInWidth,
                allowsMultipleSelection: false,
                circleBackgroundColor: .secondarySystemGroupedBackground,
                circleContentInsets: UIEdgeInsets(top: 11, left: 11, bottom: 11, right: 11),
                accessibilityLabelProvider: { hexColor, isSelected in
                    name(for: hexColor, isSelected: isSelected)
                },
                hexColorToggled: { [weak self] hexColor in
                    self?.colorChange.onNext(hexColor)
                }
            )
            colorPicker.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(colorPicker)
            self.colorPicker = colorPicker

            NSLayoutConstraint.activate([
                colorPicker.topAnchor.constraint(equalTo: contentView.topAnchor),
                colorPicker.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                colorPicker.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.colorPickerInset),
                colorPicker.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -Self.colorPickerInset)
            ])

            func name(for color: String, isSelected: Bool) -> String {
                let colorName = AnnotationsConfig.colorNames[color] ?? L10n.unknown
                return !isSelected ? colorName : L10n.Accessibility.Pdf.selected + ": " + colorName
            }
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
        // The rows decide the height, so they're arranged for the cell's width first
        colorPicker?.arrangeRows(forWidth: targetSize.width - (2 * Self.colorPickerInset))
        return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority, verticalFittingPriority: verticalFittingPriority)
    }

    override func layoutSubviews() {
        colorPicker?.arrangeRows(forWidth: contentView.bounds.width - (2 * Self.colorPickerInset))
        super.layoutSubviews()
    }

    func setup(selectedColor: String, annotationType: AnnotationType) {
        guard let colorPicker else { return }
        let colors = annotationType.colors
        for view in colorPicker.arrangedSubviews {
            guard let colorRow = view as? UIStackView else { continue }
            for view in colorRow.arrangedSubviews {
                guard let circleView = view as? ColorPickerCircleView else { continue }
                circleView.isHidden = !colors.contains(circleView.hexColor)
            }
        }
        colorPicker.setSelected(hexColor: selectedColor)
    }
}
