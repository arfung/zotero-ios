//
//  ColorPickerStackView.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 18/11/23.
//  Copyright © 2023 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

import RxSwift

class ColorPickerStackView: UIStackView {
    enum ColumnsDistribution {
        case fixed(numberOfColumns: Int)
        /// As many columns as fit in the width given to `arrangeRows(forWidth:)`, so the rows can follow the window, like when iPhone Duo folds
        /// or unfolds.
        case fitInWidth
    }

    let hexColors: [String]
    let columnsDistribution: ColumnsDistribution
    let allowsMultipleSelection: Bool
    let circleBackgroundColor: UIColor
    let circleSize: CGFloat
    let circleOffset: CGFloat
    let circleSelectionLineWidth: CGFloat
    let circleSelectionInset: UIEdgeInsets
    let circleContentInsets: UIEdgeInsets
    let trailingSpacerViewProvider: (_ row: Int) -> UIView?
    let accessibilityLabelProvider: (_ hexColor: String, _ isSelected: Bool) -> String?
    let hexColorToggled: (_ hexColor: String) -> Void
    private let disposeBag: DisposeBag
    private var allCircleViews: [ColorPickerCircleView] = []
    private var arrangedColumns = 0

    init(
        hexColors: [String],
        columnsDistribution: ColumnsDistribution,
        allowsMultipleSelection: Bool,
        circleBackgroundColor: UIColor,
        circleSize: CGFloat = 22,
        circleOffset: CGFloat = .zero,
        circleSelectionLineWidth: CGFloat = 1.5,
        circleSelectionInset: UIEdgeInsets = UIEdgeInsets(top: 2, left: 2, bottom: 2, right: 2),
        circleContentInsets: UIEdgeInsets = .zero,
        trailingSpacerViewProvider: @escaping (_ row: Int) -> UIView? = { _ in nil },
        accessibilityLabelProvider: @escaping (_ hexColor: String, _ isSelected: Bool) -> String? = { _, _ in nil },
        hexColorToggled: @escaping (_ hexColor: String) -> Void
    ) {
        self.hexColors = hexColors
        self.columnsDistribution = columnsDistribution
        self.allowsMultipleSelection = allowsMultipleSelection
        self.circleBackgroundColor = circleBackgroundColor
        self.circleSize = circleSize
        self.circleOffset = circleOffset
        self.circleSelectionLineWidth = circleSelectionLineWidth
        self.circleSelectionInset = circleSelectionInset
        self.circleContentInsets = circleContentInsets
        self.trailingSpacerViewProvider = trailingSpacerViewProvider
        self.accessibilityLabelProvider = accessibilityLabelProvider
        self.hexColorToggled = hexColorToggled
        disposeBag = DisposeBag()
        super.init(frame: .zero)

        setup()

        func setup() {
            spacing = circleOffset
            axis = .vertical

            var circleViews: [ColorPickerCircleView] = []
            for hexColor in hexColors {
                let circleView = ColorPickerCircleView(hexColor: hexColor)
                circleView.backgroundColor = circleBackgroundColor
                circleView.circleSize = CGSize(width: circleSize, height: circleSize)
                circleView.selectionLineWidth = circleSelectionLineWidth
                circleView.selectionInset = circleSelectionInset
                circleView.contentInsets = circleContentInsets
                circleView.isAccessibilityElement = true
                circleView.accessibilityLabel = accessibilityLabelProvider(hexColor, false)
                circleView.tap
                    .observe(on: MainScheduler.instance)
                    .subscribe(onNext: { [weak self] _ in
                        self?.hexColorToggled(hexColor)
                    })
                    .disposed(by: disposeBag)
                circleViews.append(circleView)
            }
            self.allCircleViews = circleViews

            switch columnsDistribution {
            case .fixed(let numberOfColumns):
                arrangeRows(columns: numberOfColumns)

            case .fitInWidth:
                // Until there's a width to fit, all colors go in one row
                arrangeRows(columns: hexColors.count)
            }
        }
    }

    /// Arranges the colors in rows that fit in the given width. The view that holds the picker calls this as its own width changes, because the
    /// picker's width follows its rows.
    func arrangeRows(forWidth width: CGFloat) {
        guard case .fitInWidth = columnsDistribution else { return }
        arrangeRows(columns: max(1, Int(width / (circleSize + circleOffset + circleContentInsets.left + circleContentInsets.right))))
    }

    private func arrangeRows(columns: Int) {
        let columns = max(1, columns)
        guard columns != arrangedColumns else { return }
        arrangedColumns = columns
        for view in arrangedSubviews {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let rows = Int(ceil(Float(allCircleViews.count) / Float(columns)))
        for idx in 0..<rows {
            var colorViews: [UIView] = Array(allCircleViews[(idx * columns)..<min((idx + 1) * columns, allCircleViews.count)])

            if let trailingSpacerView = trailingSpacerViewProvider(idx) {
                colorViews.append(trailingSpacerView)
            }

            let colorRow = UIStackView(arrangedSubviews: colorViews)
            colorRow.distribution = .fill
            colorRow.spacing = circleOffset
            colorRow.axis = .horizontal
            addArrangedSubview(colorRow)
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectedHexColors: [String] {
        var selectedHexColors: [String] = []
        for circleView in circleViews() {
            if circleView.isSelected {
                selectedHexColors.append(circleView.hexColor)
            }
        }
        return selectedHexColors
    }

    var selectedHexColor: String? {
        selectedHexColors.first
    }

    func setSelected(hexColors: [String]) {
        for circleView in circleViews() {
            let isSelected: Bool
            if allowsMultipleSelection {
                isSelected = hexColors.contains(circleView.hexColor)
            } else {
                isSelected = hexColors.first == circleView.hexColor
            }
            circleView.isSelected = isSelected
            circleView.accessibilityLabel = accessibilityLabelProvider(circleView.hexColor, isSelected)
        }
    }

    func setSelected(hexColor: String?) {
        if let hexColor {
            setSelected(hexColors: [hexColor])
        } else {
            setSelected(hexColors: [])
        }
    }

    private func circleViews() -> [ColorPickerCircleView] {
        allCircleViews
    }
}
