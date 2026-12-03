import XCTest

@testable import Today

/// L'ordre d'Échap : ce qui est par-dessus se ferme d'abord, un seul à la fois.
@MainActor
final class EscapeRouterTests: XCTestCase {
  private var closed: [String] = []

  private func handler(_ level: EscapeRouter.Level, _ name: String, active: Bool = true)
    -> EscapeRouter.Handler
  {
    EscapeRouter.Handler(level: level, isActive: active) { [unowned self] in closed.append(name) }
  }

  func testTheNearestLevelClosesAlone() {
    let router = EscapeRouter()
    router.register(handler(.editing, "carte"))
    router.register(handler(.search, "recherche"))
    router.register(handler(.panel, "panneau"))

    XCTAssertTrue(router.handle())
    XCTAssertEqual(closed, ["panneau"])
  }

  /// Une recherche ouverte au-dessus d'une édition : la recherche d'abord, toujours.
  func testSearchBeforeEditing() {
    let router = EscapeRouter()
    router.register(handler(.search, "recherche"))
    router.register(handler(.editing, "carte"))
    router.handle()
    XCTAssertEqual(closed, ["recherche"])
  }

  func testInactiveOrRemovedHandlersLetTheKeyThrough() {
    let router = EscapeRouter()
    let palette = handler(.field, "palette", active: false)
    let panel = handler(.panel, "panneau")
    router.register(palette)
    router.register(panel)
    router.unregister(panel)

    XCTAssertFalse(router.handle())
    XCTAssertEqual(closed, [])
    palette.isActive = true
    XCTAssertTrue(router.handle())
    XCTAssertEqual(closed, ["palette"])
  }

  func testAtTheSameLevelTheLatestWins() {
    let router = EscapeRouter()
    router.register(handler(.panel, "ancien"))
    router.register(handler(.panel, "récent"))
    router.handle()
    XCTAssertEqual(closed, ["récent"])
  }
}
