# Bloqueio do app no iOS (Face ID, Touch ID ou código do iPhone)

Paridade com o Android (`SoftSpend.App.Front.Android/docs/bloqueio-do-app.md`, decisão do usuário de 08/12).
A **tabela de estados é a mesma** e está lá; este documento só diz como o iOS a aplica.
Opcional, desligado por padrão, ligado no Perfil ("Bloquear o app").

## Peças

| Peça | Arquivo | O que faz |
|---|---|---|
| Máquina de estados | `Services/EstadoDoBloqueio.swift` | `MaquinaDoBloqueio.transicao(estado, evento, podeTrancar:)`, pura, um ramo por linha da tabela (o código da linha está no comentário). |
| Bloqueio | `Services/BloqueioDoApp.swift` | `BloqueioDoApp.shared`: guarda o estado, traduz as fases da cena e os pedidos em eventos; relógio injetado (`RelogioMonotonico`). |
| Preferência | `BloqueioSalvo` (mesmo arquivo) | `bloqueioAtivo` no `UserDefaults` do App Group (`PainelHoje.chaveBloqueio`), padrão desligado; o widget lê a mesma chave. |
| Pedido ao sistema | `Biometria` (mesmo arquivo) | `LAContext` com `.deviceOwnerAuthentication` (Face ID/Touch ID com o código como alternativa), motivo "Desbloqueie para ver seus gastos". |
| Cortina | `Scenes/BloqueioView.swift` | `CortinaNaCena`: uma `UIWindow` própria por cena, em `.alert + 1`, acima de folhas, capas e alertas. |
| Linha no Perfil | `PerfilView` | "Bloquear o app" com chave e o apoio "Pede o Face ID, o Touch ID ou o código do iPhone ao abrir o SoftSpend." |

`NSFaceIDUsageDescription` está nas duas configurações do target (sem ela o app fecha no primeiro pedido de Face ID).

## Como a tabela vira iOS

- `comecou` = a cena fica `.active`; `parou` = a cena vai para `.background`.
  O `.inactive` não entra na máquina: é o que o próprio Face ID provoca (e a Central de Controle).
- A fase vem do `scenePhase` da raiz (`SoftexVamoApp`), com `initial: true`: a primeira fase é a partida a frio.
- Prazo: mais de 30 s fora tranca; 30 s cravados não.
  O relógio é `CLOCK_MONOTONIC`, que não volta com a mudança de hora e continua contando com o iPhone dormindo
  (o `systemUptime` para no sono e deixaria o app aberto depois de horas de tela apagada).
- `podeTrancar` = chave ligada **e** sessão (`isAuthenticated` ou `user_data` salvo).
  O `user_data` cobre o app acordado pelo atalho com o iPhone trancado, quando o token ainda não é legível.
- Uma entrada só: o atalho não abre o app, então nenhum pedido descarta outro (`podeDescartarOAtual` é sempre
  `false` e a linha Q4 só existe nos testes da máquina).
- Pedido automático: ao trancar com a cena ativa, uma vez (`tarefaAutomatica`).
  Também quando um pedido do Perfil termina trancando (T7) com a cena já ativa.

## Resultado do pedido

| Erro do `LAContext` | Vira |
|---|---|
| sucesso | `desbloqueou` |
| `userCancel`, `systemCancel`, `appCancel`, `userFallback` | `cancelou` (sem log) |
| `passcodeNotSet` (também no `canEvaluatePolicy`) | `semTrava`: desliga, abre e avisa "Bloqueio desligado" |
| `notInteractive` | não abriu (`nil`) |
| qualquer outro | erro: `falhou`, uma linha no log `pedido de desbloqueio falhou (<tipo> <domínio> <código>)`, nunca a mensagem |
| `CancellationError` da `Task` | `interrompido` (sem log) |

Erro e cancelamento terminam igual na tabela (continua trancado, espera o toque), mas só o erro vai ao log.

## Cortina

- Três estados (`EstadoDaCortina`): `aberta`; `privacidade` (só a marca); `trancada`
  ("SoftSpend bloqueado", "Desbloquear" e "Sair da conta").
- Com a chave ligada, a privacidade cobre o app sempre que a cena não está ativa: no seletor de apps a foto mostra
  só a marca. A exceção é o Face ID do Perfil (cena inativa com pedido aberto e cortina aberta): não cobre a tela por trás dele.
- A janela é modal para o VoiceOver (`accessibilityViewIsModal`): nenhum gasto é lido por baixo.
- Trancada (ou indo ao segundo plano), o teclado é fechado; o texto digitado fica no campo.
- O app de baixo continua montado: folhas, rascunhos e telas abertas voltam como estavam.
- "Sair da conta" chama o `logout()`, que desliga o bloqueio (`AuthService.desligarBloqueio`).

## Entradas fora da tela principal

- Widget: o app grava no App Group só `bloqueioAtivo`; com a chave ligada o resumo da viagem é apagado
  (`PainelHojeApp.atualizar`) e `PainelHoje.conteudoDoWidget` devolve `.bloqueado` mesmo com um resumo antigo.
  O widget deve mostrar `PainelHoje.textoBloqueado` ("Abra o app para ver"). Mudar a chave regrava e recarrega o widget.
  O target do widget ainda não existe neste repositório: quando for criado, ele lê só `conteudoDoWidget`.
- Atalho "Registrar gasto" (Apple Pay): a automação roda sem abrir o app e com o iPhone trancado, então não dá para
  pedir o Face ID. A compra continua sendo gravada, mas a resposta (que aparece na tela bloqueada) não mostra valor,
  estabelecimento, viagem, dia nem cartão (`RegistrarGastoIntent.resposta`).
- Avisos de diária: com a chave ligada, os mesmos textos do Android, sem valor nem cidade.

## Perfil

- Ligar e desligar pedem antes o Face ID, o Touch ID ou o código; cancelou, fica como estava.
- iPhone sem código: a chave fica apagada e o apoio vira "Ligue o código do iPhone para usar esta opção."
  (relido ao abrir o Perfil e ao voltar dos Ajustes). Se já estava ligada, ainda dá para desligar.

## Testes

- `SoftSpendTests/EstadoDoBloqueioTests.swift`: um teste por linha da tabela (C1–C9, P1–P6, Q1–Q5, T1–T8, D1–D3).
- `SoftSpendTests/BloqueioDoAppTests.swift`: o bloqueio com relógio falso e pedido falso (29 s, 30 s, 31 s,
  partida a frio, cancelar × erro, sem código, Perfil, cortina, `LAError`), widget, atalho e avisos.

## Teste no aparelho (vai no PR)

1. Ligar no Perfil (pede o Face ID); sair por mais de 30 s e voltar: cortina e pedido sozinho.
2. Cancelar: fica trancado; "Desbloquear" abre. 29 s fora não tranca.
3. Seletor de apps com a chave ligada: só a marca do SoftSpend.
4. Folha de lançar gasto aberta com valor digitado: some ao trancar e volta igual ao desbloquear.
5. "Sair da conta" na cortina: vai ao "Entrar" com a chave desligada.
6. iPhone sem código (simulador sem código): a chave não liga e o apoio explica.
7. Atalho do Apple Pay com a chave ligada: a resposta não mostra valor nem viagem.
