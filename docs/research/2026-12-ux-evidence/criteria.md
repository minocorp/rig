# 판정 기준

설계 문서, 목업, 버그 수정이 근거 있는 작업인지 판정할 때 쓴다. 근거의 전체 기록은 [`raw/`](raw/)에 있다.

## 판정 방법에서 지킬 것

- **"slop인가?"라고 묻지 않는다.** slop을 측정한 논문에서 GPT-5 등 LLM의 판정은 사람과 거의 일치하지 않았고(κ ≈ 0), 사람이 slop이라고 한 것을 대부분 놓쳤다. 사람끼리의 일치도 낮았다(κ −0.15~0.29). [Shaib 외, 2025](https://arxiv.org/html/2509.19163v2)
- **아래 항목마다 구체적인 반례를 찾게 한다.** 반례를 못 찾으면 "통과"가 아니라 "못 찾음"으로 적는다.
- **평가자를 둘 이상 둔다.** 사용성 평가자끼리 찾은 문제가 겹치는 비율은 5~65%였다. [Hertzum·Jacobsen](https://forskning.ruc.dk/da/publications/the-evaluator-effect-a-chilling-fact-about-usability-evaluation-m/) (조사 요약으로만 확인)
- **LLM 검토는 후보를 찾는 데만 쓴다.** GPT-4o가 전문가가 찾은 문제의 21%만 찾았다는 [연구](https://arxiv.org/abs/2506.16345)와 73~77%를 찾았다는 [연구](https://arxiv.org/abs/2507.02306)가 엇갈린다. 실제 사용자 확인을 대신하지 못한다.
- **판별에 쓰지 않는 신호**: 줄표, 특정 단어, AI 판별기 점수, 느낌. 근거가 약하거나 반박되어 있다.

## A. AI slop의 공통 성질을 뒤집은 기준

합의된 정의는 없다. 여러 정의가 공통으로 꼽는 것은 겉만 그럴듯함, 만드는 노력보다 읽는 노력이 큼, 확인하지 않음, 요청하지 않은 것을 떠넘김이다. AI를 썼다는 사실 자체는 기준이 아니다.

| # | 기준 | 실패의 예 | 근거 |
|---|---|---|---|
| A1 | 사실 주장은 확인할 수 있고 실제로 맞다 | 출처나 코드 위치가 틀림. 추측을 사실처럼 씀 | slop 논문의 사실성 항목 |
| A2 | 이 제품이 아니면 할 수 없는 말이다 | 앱 이름만 바꾸면 어디에나 맞는 원칙이나 화면 | 밀도와 관련성 항목 |
| A3 | 읽는 비용보다 가치가 크다 | 결정에 쓰이지 않는 절, 반복, 채우기용 항목 | [LLVM 정책](https://llvm.org/docs/AIToolPolicy.html)의 원칙 |
| A4 | 요청한 문제를 푼다 | 문제와 연결되지 않는 기능을 더함 | [Willison, 2024](https://simonwillison.net/2024/May/8/slop/) |
| A5 | 대안과 반대 근거를 밝힌다 | 하나의 답만 최선이라고 함 | 이 조사의 기준 |
| A6 | 코드는 실제로 동작하는 것을 보았고, 수정을 되돌리면 실패하는 테스트가 있다 | 테스트가 구현을 되풀이할 뿐임 | [Willison, 2025](https://simonwillison.net/2025/Dec/18/code-proven-to-work/) |

## B. Apple 지침

[공식]은 HIG 원문에서 직접 확인한 것이다.

| # | 지침 |
|---|---|
| B1 | 메뉴 막대 아이콘은 팝오버가 아니라 메뉴를 연다. 메뉴로 하기에 너무 복잡할 때만 팝오버를 쓴다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar) |
| B2 | 메뉴 막대 아이콘이 보인다고 가정하지 않는다. 다른 길도 둔다 [공식, 같은 문서] |
| B3 | 설정은 적게 둔다. 설정 창은 보통 도구 막대로 화면을 바꾸고, 창 크기는 화면에 맞추며, 최소화와 확대 버튼은 끈다. 제목은 지금 화면을 따르고 마지막 화면을 복원한다. 사이드바와 검색은 언급이 없다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/settings) |
| B4 | 온보딩은 꼭 필요할 때만, 짧고 건너뛸 수 있게 한다. 직접 해 보게 한다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/onboarding) |
| B5 | 권한은 앱이 동작하는 데 꼭 필요하면 온보딩에서, 아니면 그 기능을 처음 쓸 때 요청한다 [공식, 같은 문서] |
| B6 | 시스템 권한 창 앞에 띄우는 화면의 버튼에는 "Allow"를 쓰지 않는다. "Continue"처럼 쓰고, 다른 버튼을 두지 않는다. 카메라나 위치 같은 권한에 대한 지침이며, 손쉬운 사용은 예시에 없다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/privacy) |
| B7 | 단축키는 Command를 먼저 쓰고, Option은 드물게, Control은 피한다. 앱 안 단축키에 대한 지침이며, 전역 단축키는 언급이 없다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/keyboards) |
| B8 | 상태를 색만으로 구분하지 않는다. 목록 밖에서는 스위치 대신 켜고 끄는 버튼을 쓴다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/toggles) |
| B9 | 흔한 삭제는 경고 대신 되돌리기를 준다. 경고는 드물고 되돌릴 수 없는 일에만 쓴다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/alerts) |
| B10 | Liquid Glass는 조작 층에 쓰고 내용 층에는 쓰지 않는다 [[공식]](https://developer.apple.com/design/human-interface-guidelines/materials) |

지침과 다르면 자동으로 실패는 아니다. **다르다는 사실과 그 이유를 밝히지 않은 것**이 실패다.

## C. 사용성 근거

| # | 기준 | 근거의 세기 |
|---|---|---|
| C1 | 자동으로 사라지는 메시지는 같은 정보를 다른 곳에서도 볼 수 있어야 하고, 보조 기술에도 알려야 한다 ([WCAG 2.2.1](https://www.w3.org/WAI/WCAG22/Understanding/timing-adjustable.html), [4.1.3](https://www.w3.org/WAI/WCAG22/Understanding/status-messages.html)) | 규칙으로는 강함 |
| C2 | 단축키 안내는 실제로 배우게 되는지로 평가한다. 단축키 사용은 늘었지만 전체 속도는 빨라지지 않은 연구가 있다 ([Skillometers](https://research.autodesk.com/app/uploads/2023/03/skillometers-reflective-widgets-that.pdf_reco6nF5Pb4FQHd2x.pdf), 24명) | 중간. 실험실 |
| C3 | 권한은 쓸 때 묻는 편이 사용자의 뜻과 더 잘 맞는다 (84% 대 25%, [131명](https://www.ieee-security.org/TC/SP2017/papers/278.pdf)). 안드로이드 연구다 | 중간. macOS에 그대로 옮길 수 없음 |
| C4 | 같은 키를 반복해 결과가 바뀌면 지금 상태가 보여야 한다 ([모드 오류](https://billbuxton.com/ModeErrors.html)). 반복 단축키를 직접 다룬 연구는 찾지 못했다 | 약함 |
| C5 | 명령 검색, 설정 검색, 사이드바의 효과를 보인 연구는 **찾지 못했다**. 넣는다면 가설이라고 적고 확인 방법을 둔다 | 근거 없음 |
| C6 | 기능이 많은 제품은 고를 때 좋아 보이지만 쓰고 나면 만족이 낮아질 수 있다 (Thompson 외, 2005, 보도 자료로 확인) | 중간. 소비자 기기 |

## D. 비슷한 앱

[비슷한 앱 조사](raw/comparable-apps.md)를 기준으로 본다. 같은 방식을 쓰는 앱이 있는지, 사용자가 불평한 방식은 아닌지 확인한다. 많이 쓴다는 것만으로는 근거가 되지 않는다.
