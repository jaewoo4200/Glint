# Glint · 라이선스와 출처

Copyright (c) 2026 Jaewoo Lee

Copyright (c) 2026 skjing123-sketch (Effi portions)

이 안내는 [Glint 공개 저장소](https://github.com/jaewoo4200/Glint)에 공개한 코드와 문서에 적용됩니다.

This notice covers the code and documentation published in the [public Glint repository](https://github.com/jaewoo4200/Glint).

Glint의 소스 코드와 문서는 [MIT 라이선스](LICENSE)로 배포합니다. 수정, 재배포, 상업적 이용이 가능합니다. 사본이나 상당 부분을 배포할 때는 두 저작권 고지와 허가 문구를 함께 포함하세요.

Glint’s source code and documentation are available under the [MIT License](LICENSE). You may modify, redistribute and use the software commercially. Include both copyright notices and the permission notice in all copies or substantial portions.

## Effi

Glint의 자동화 기능은 [skjing123-sketch/Effi v0.1.1](https://github.com/skjing123-sketch/Effi/tree/ffe356750c02ed361103cc93ebf9b52c8e82bb0c)의 구현 파일 11개와 테스트 파일 5개를 바탕으로 만들었습니다. 원저작자의 허락을 받아 아래 16개 파일을 MIT 라이선스로 배포합니다. 이 적용 범위는 Glint에 포함된 버전에 한정되며, Effi 원본 저장소의 라이선스는 변경되지 않습니다.

With permission from the author of Effi, the 11 implementation files and five test files listed below are distributed under the same MIT License as the rest of Glint. This grant covers the versions included in Glint. The upstream Effi repository retains its own licensing terms.

| 경로 · Directory | 파일 · Files |
| --- | --- |
| [Automation](Glint/GlintKit/Automation) | [AppActions.swift](Glint/GlintKit/Automation/AppActions.swift), [AppsView.swift](Glint/GlintKit/Automation/AppsView.swift), [Dashboard.swift](Glint/GlintKit/Automation/Dashboard.swift), [FileActions.swift](Glint/GlintKit/Automation/FileActions.swift), [FileViews.swift](Glint/GlintKit/Automation/FileViews.swift), [HomeView.swift](Glint/GlintKit/Automation/HomeView.swift), [Model.swift](Glint/GlintKit/Automation/Model.swift) |
| [AutomationCore](Glint/GlintKit/AutomationCore) | [Activity.swift](Glint/GlintKit/AutomationCore/Activity.swift), [Documents.swift](Glint/GlintKit/AutomationCore/Documents.swift), [Organization.swift](Glint/GlintKit/AutomationCore/Organization.swift), [Storage.swift](Glint/GlintKit/AutomationCore/Storage.swift) |
| [Tests/AutomationCoreTests](Glint/GlintKit/Tests/AutomationCoreTests) | [ActivityTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/ActivityTests.swift), [DocumentTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/DocumentTests.swift), [OrganizationTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/OrganizationTests.swift), [StorageTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/StorageTests.swift) |
| [Tests/AutomationTests](Glint/GlintKit/Tests/AutomationTests) | [ModelTests.swift](Glint/GlintKit/Tests/AutomationTests/ModelTests.swift) |

## 참고 자료 · References

The [cleanup catalog](Glint/GlintKit/Core/Catalog/GlintJunkCatalog.swift) used the [PureMac catalog](https://github.com/momenbasel/PureMac/tree/1fbebb9840f2919a7d7fb71210c6ed37fe39f193) as a reference checklist.
