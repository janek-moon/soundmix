# SoundMix

macOS 메뉴바에서 **앱별(소스별) 음량**을 조절하는 프로토타입. SoundSource의 핵심 기능(앱별 볼륨/음소거)을 Apple 공식 API인 **Core Audio process tap**(macOS 14.2+)으로 구현했다 — 가상 드라이버·커널확장·재부팅 없음.

## 동작 원리

1. `kAudioHardwarePropertyProcessObjectList`로 오디오 클라이언트를 연 앱을 열거해 메뉴바 패널에 나열한다.
2. 슬라이더를 100%에서 처음 움직이면 그 앱의 프로세스들에 `CATapDescription(muteBehavior: .mutedWhenTapped)` 탭을 생성한다 — 앱의 원본 출력은 음소거되고 샘플이 우리 쪽으로 들어온다.
3. 탭 전용 private aggregate device의 IOProc이 샘플을 락프리 링버퍼에 쓰고, 별도 HAL Output AudioUnit이 링버퍼를 읽어 **게인을 곱한 뒤** 현재 기본 출력장치로 재생한다. 슬라이더 = 게인.
4. 한 번도 조절하지 않은 앱은 아예 탭하지 않아 네이티브 오디오 경로를 그대로 유지한다. 단, 한 번이라도 조절한 앱은 슬라이더를 100%로 되돌려도 앱이 종료될 때까지 탭이 유지된다(게인 1.0 투명 통과) — 전환 시 소리 끊김을 첫 조작 1회로 제한하기 위한 설계다.

출력장치를 aggregate에 중첩하지 않고 독립 AUHAL로 재생하는 구조(링버퍼 + Catmull-Rom 드리프트 보정)는 [Fabar](https://github.com/gigaptera/fabar)(MIT)의 검증된 설계를 가져온 것이다. USB/Thunderbolt/멀티아웃 장치를 재구성하지 않아 왜곡이 없다.

## 빌드 & 실행

```bash
./build.sh          # swift build + SoundMix.app 번들 조립 + ad-hoc 서명
open build/SoundMix.app
```

- 요구사항: macOS 14.4+, Xcode(또는 Command Line Tools) — Swift 6 툴체인.
- 메뉴바의 슬라이더 아이콘을 클릭하면 오디오 사용 중인 앱 목록이 뜬다.
- **첫 슬라이더 조작 시** "시스템 오디오 녹음" 권한 프롬프트가 뜬다. 허용해야 동작한다.
  (거부하면 패널 상단에 권한 안내 배너가 표시된다.)

## 프로토타입 한계

- ad-hoc 서명이라 **재빌드하면 TCC 권한을 다시 물어볼 수 있다** (서명 identity가 매번 바뀜).
- 출력장치 변경/절전 해제 시 탭 세션을 통째로 재구성한다 — 짧은 소리 끊김이 있을 수 있다 (FineTune처럼 듀얼탭 크로스페이드로 개선 가능).
- 볼륨은 앱 재시작 시 초기화된다 (영속화 미구현).
- 브라우저는 헬퍼 프로세스 전체가 하나의 행으로 묶인다 (탭별 볼륨 없음).
- 부스트(>100%), EQ, 앱별 출력장치 라우팅은 미구현 — process tap 구조상 모두 추가 가능.

## 크레딧

- 오디오 코어(`Sources/SoundMix/Audio/`)와 앱 모니터는 [Fabar](https://github.com/gigaptera/fabar) (MIT License, Copyright (c) 2024-2026 Gigaptera)에서 어댑테이션.
- process tap 패턴의 원전: [AudioCap](https://github.com/insidegui/AudioCap) (BSD-2), Apple "[Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)".
