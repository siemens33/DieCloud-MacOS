import Foundation

enum MainWindowGeometry {
    static func settingsPanelWidth(for contentWidth: CGFloat) -> CGFloat {
        min(420, max(304, contentWidth * 0.30 + 84))
    }

    /// Подгоняем только начальный или сохранённый прямоугольник. Ручной размер дальше управляется AppKit.
    static func fittedFrame(_ frame: CGRect, in visibleFrame: CGRect, minimum: CGSize, restoring: Bool) -> CGRect {
        guard !visibleFrame.isEmpty else { return frame }
        let minWidth = min(minimum.width, visibleFrame.width)
        let minHeight = min(minimum.height, visibleFrame.height)
        // Первое окно оставляет место для увеличения и не прячется под Dock.
        let maxWidth = restoring ? visibleFrame.width : max(minWidth, visibleFrame.width * 0.92)
        let maxHeight = restoring ? visibleFrame.height : max(minHeight, visibleFrame.height * 0.92)
        let width = min(max(frame.width, minWidth), maxWidth)
        let height = min(max(frame.height, minHeight), maxHeight)

        if restoring && frame.intersects(visibleFrame) {
            return CGRect(x: min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width),
                          y: min(max(frame.maxY - height, visibleFrame.minY), visibleFrame.maxY - height),
                          width: width, height: height)
        }
        // После отключения монитора возвращаем окно в центр доступного экрана.
        return CGRect(x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2,
                      width: width, height: height)
    }
}
