# Glint · 라이선스와 출처

Copyright (c) 2026 Jaewoo Lee

Glint 자체 코드와 문서에 [MIT 라이선스](LICENSE)를 적용합니다. MIT 적용 부분은 수정, 상업적 이용, 재배포가 가능합니다. 사본이나 상당 부분을 배포할 때는 저작권 및 허가 고지를 함께 포함하세요.

Glint’s original code and documentation are licensed under the [MIT License](LICENSE). You may modify, use commercially and redistribute the MIT-covered material. Include the copyright and permission notices in all copies or substantial portions.

## Effi

[skjing123-sketch/Effi v0.1.1](https://github.com/skjing123-sketch/Effi/tree/ffe356750c02ed361103cc93ebf9b52c8e82bb0c)에서 가져와 수정한 파일의 원저작권은 Effi 저자에게 있습니다. 아래 16개 파일은 MIT 적용 범위에서 제외합니다. Effi 저자는 Glint 앱 배포와 수정한 소스 공개를 허락했습니다. 이 파일이나 이를 포함한 앱을 재사용·재배포하려면 원저작자의 허락을 별도로 확인하세요.

The original Effi code remains the property of its author. The following 16 files are excluded from the MIT license. The Effi author authorized distribution of Glint and publication of the adapted source. For reuse or redistribution of these files, including as part of a compiled app, check permission separately with the original author.

| 경로 · Directory | 파일 · Files |
| --- | --- |
| [Automation](Glint/GlintKit/Automation) | [AppActions.swift](Glint/GlintKit/Automation/AppActions.swift), [AppsView.swift](Glint/GlintKit/Automation/AppsView.swift), [Dashboard.swift](Glint/GlintKit/Automation/Dashboard.swift), [FileActions.swift](Glint/GlintKit/Automation/FileActions.swift), [FileViews.swift](Glint/GlintKit/Automation/FileViews.swift), [HomeView.swift](Glint/GlintKit/Automation/HomeView.swift), [Model.swift](Glint/GlintKit/Automation/Model.swift) |
| [AutomationCore](Glint/GlintKit/AutomationCore) | [Activity.swift](Glint/GlintKit/AutomationCore/Activity.swift), [Documents.swift](Glint/GlintKit/AutomationCore/Documents.swift), [Organization.swift](Glint/GlintKit/AutomationCore/Organization.swift), [Storage.swift](Glint/GlintKit/AutomationCore/Storage.swift) |
| [Tests/AutomationCoreTests](Glint/GlintKit/Tests/AutomationCoreTests) | [ActivityTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/ActivityTests.swift), [DocumentTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/DocumentTests.swift), [OrganizationTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/OrganizationTests.swift), [StorageTests.swift](Glint/GlintKit/Tests/AutomationCoreTests/StorageTests.swift) |
| [Tests/AutomationTests](Glint/GlintKit/Tests/AutomationTests) | [ModelTests.swift](Glint/GlintKit/Tests/AutomationTests/ModelTests.swift) |

[Automation/Integration.swift](Glint/GlintKit/Automation/Integration.swift)는 Glint에서 작성한 연결 코드로 MIT를 적용합니다.

## 참고 자료 · References

The [cleanup catalog](Glint/GlintKit/Core/Catalog/GlintJunkCatalog.swift) used the [PureMac catalog](https://github.com/momenbasel/PureMac/tree/1fbebb9840f2919a7d7fb71210c6ed37fe39f193) as a reference checklist.
