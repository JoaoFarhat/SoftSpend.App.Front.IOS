# Leitura no aparelho das notas fiscais (iOS e Android)

Spec de 12/12/2026. Pedido do usuário em 08/12. Vale para o app iOS (este repositório) e, espelhada, para o Android (`JoaoFarhat/SoftSpend.App.Android`, que não foi lido para esta spec — ver §8).

## 1. O que existe e o que está errado

Ao lançar um gasto com foto, `LancamentoGasto.ler` roda primeiro a leitura **no aparelho** (`ComprovanteOCRLocal` → Vision → `InterpretadorComprovante`) e preenche título, valor e categoria na hora; depois a IA do servidor (Gemini) sobrescreve. A leitura local é o que o usuário vê se a IA falha, demora ou está no limite diário ("Leitura feita no aparelho. Confira os valores antes de salvar."). Um valor errado e confiante é pior que campo vazio: a pessoa tende a confiar.

Achados no código (12/12):

1. **Ordem dos trechos** (`ComprovanteOCRLocal.reconhecerTexto`): ordena as observações do Vision só por `midY`. O Vision devolve trechos, não linhas: "TOTAL" e "R$ 45,90" da mesma linha visual são dois trechos, com `midY` quase igual e ordem entre eles decidida por diferenças de poucos pixels. Podem sair separados por outro trecho da mesma altura ("TOTAL", "QTD 3", "45,90") ou invertidos ("45,90" antes de "TOTAL"). Foto levemente inclinada piora.
2. **Escolha do total** (`encontrarValor`):
   - rótulo e valor em linhas separadas só funciona se o valor for exatamente a linha seguinte;
   - `valoresMonetarios(...).max()` na linha do rótulo: "TOTAL ... 3 x 10,00 ... 30,00" devolve o maior, não o do fim da linha;
   - `"total"` casa "Tributos **totais** aproximados R$ 12,30" e "Total de itens";
   - `"valor pago"` / `"vlr pago"` são rótulos de total, mas na NFC-e o "Valor pago" é o **dinheiro entregue** (100,00) quando há troco;
   - **sem rótulo, devolve o MAIOR valor da nota** (dinheiro entregue, valor de cartão com gorjeta, total de tributos...).
3. **Data**: não é lida.
4. **Nome da loja** (`encontrarTitulo`): primeira linha "com cara de nome" entre as 8 primeiras. Em NFC-e o cabeçalho tem "DANFE NFC-e", "Documento Auxiliar...", "via do consumidor" antes da razão social, e a razão social vem logo acima do CNPJ.

## 2. Objetivo e não-objetivos

- Acertar mais o **valor total**, e **nunca** preencher um valor que a nota não sustenta: na dúvida, `nil` (campo vazio; a IA ou a pessoa preenche).
- Ler a **data** da nota e melhorar o **nome da loja**.
- Medir antes e depois, com números.
- Fora: trocar o motor (Vision/ML Kit), mexer na IA do servidor, itens da nota, e **aplicar a data no formulário** (ver §9, decisão do usuário).

## 3. Camada 1 — juntar trechos por linha visual

Função pura, sem Vision/ML Kit, para testar em CI e ser igual nas duas plataformas.

```swift
nonisolated struct TrechoOCR: Equatable {
    var texto: String
    var x: Double       // borda esquerda, 0...1
    var y: Double       // borda de CIMA, 0...1, cresce para baixo
    var largura: Double
    var altura: Double
}

nonisolated enum AgrupadorDeLinhas {
    static func agrupar(_ trechos: [TrechoOCR]) -> [String]
}
```

Conversão na borda: Vision tem origem embaixo à esquerda, então `y = 1 - boundingBox.maxY`. ML Kit (Android) tem pixels com origem em cima; dividir pela largura/altura da imagem. Só `ComprovanteOCRLocal` conhece o Vision.

Algoritmo:

1. Descartar trecho com `texto` vazio (após `trimmingCharacters`).
2. Ordenar por `y + altura/2` (centro vertical) crescente.
3. Percorrer em ordem; um trecho entra numa linha existente se o seu intervalo vertical se sobrepõe ao de **algum trecho já dessa linha** em pelo menos 50 % da menor altura dos dois. Comparar com o vizinho mais próximo em `x`, não com a média da linha: foto inclinada tem a linha descendo, e a média falharia nas pontas. Senão, abre linha nova.
4. Dentro de cada linha, ordenar por `x` crescente e juntar com um espaço.
5. Linhas em ordem de cima para baixo (centro vertical médio).

Contrato de teste (fixtures sintéticas, ver §7): rótulo e valor em ordem trocada; trecho de outra coluna na mesma altura; linha inclinada (último trecho 40 % da altura mais baixo); duas linhas coladas que **não** devem se juntar (sobreposição < 50 %); lista vazia; trecho vazio.

`ComprovanteOCRLocal.reconhecerTexto` passa a montar `[TrechoOCR]` das observações e chamar `AgrupadorDeLinhas.agrupar`. O resto (`interpretar(linhas:)`) não muda de assinatura.

## 4. Camada 2 — escolha do total (`encontrarValor`)

Todas as regras sobre `linhas: [String]` já agrupadas. Palavras casam como **palavra inteira** (como já é feito em `encontrarTitulo`), não por pedaço.

**Linhas descartadas como fonte de valor** (qualquer valor nelas é ignorado, também no fallback): contêm `subtotal`, `sub total`, `desconto`, `acrescimo`, `taxa`, `gorjeta`, `servico`, `troco`, `dinheiro`, `recebido`, `tributo(s)`, `aproximad*`, `lei 12.741`, `imposto(s)`, `itens` (e o texto "qtd"), `cnpj`, `cpf`, `protocolo`, `chave`.

**Hierarquia de rótulos** (testar do mais forte ao mais fraco; o primeiro que der valor vence):

1. `total a pagar`, `valor a pagar`, `valor total`, `total geral`, `total da compra`, `total r$`, `total rs`
2. `total` sozinho como palavra (linha que não está nas descartadas)
3. `valor pago`, `vlr pago`, `valor r$`, `venda`, `compra` — só em linha que **não** está depois de "forma de pagamento"/"formas de pagamento" com `dinheiro`/`troco` presentes (nesse bloco "valor pago" é o dinheiro entregue)

**Qual valor na linha do rótulo:** o **último** valor monetário da linha (o mais à direita), não o maior. Se a linha do rótulo não tem valor, olha a **linha seguinte** e, se também não, a seguinte àquela (máximo 2 linhas depois), ainda ignorando linhas descartadas.

**Várias linhas com o mesmo nível de rótulo:** vale a **última** na nota (o total fica no fim; "total" de um bloco anterior, como "Total do item", fica para trás). Se os valores das linhas de nível 1 divergem, ver reconciliação.

**Reconciliação com dinheiro e troco:** se a nota tem `dinheiro` (ou `valor pago` com troco) = D e `troco` = T, ambos válidos, então o total esperado é D − T. Se existe um candidato de rótulo igual a D − T, esse é a resposta com mais confiança; se o candidato escolhido é igual a D (dinheiro entregue) e D − T aparece como outro valor da nota, usa D − T.

**Sem rótulo (fallback):** o valor que **mais se repete** entre as linhas não descartadas (o total costuma aparecer no total e na forma de pagamento); empate → o último na nota. Se nenhum valor se repete → **`nil`**. (Hoje devolve o maior; esta é a mudança de comportamento principal e deve estar no corpo do PR.)

**Formato:** `valoresMonetarios` fica como está (já protege CNPJ). Tratar só na hora de medir — não por palpite — confusões de OCR (`O`↔`0`, `,`↔`.`, espaço no valor "45 90").

## 5. Camada 3 — data e nome da loja

**Data** (`encontrarData(em:calendario:hoje:) -> DiaMesAno?`, nova struct `DiaMesAno {ano, mes, dia}` — data de calendário sem fuso, como `docs/data-do-dia.md`):

- padrões `dd/MM/yyyy`, `dd-MM-yyyy`, `dd.MM.yyyy`, `dd/MM/yy` (yy → 20yy), com ou sem hora colada;
- candidatos descartados: linha com `validade`, `val.`, `vencimento`, `venc`, `fabricacao`, `fab`; dia/mês inválido (ex.: 31/02); data **depois de amanhã** ou **mais de 5 anos** no passado (relativo a `hoje`, injetado);
- preferência: linha com `emissao`, `emitida`, `data` ou `autorizacao`; senão, a primeira data válida da nota (o cabeçalho vem antes dos carimbos de rodapé);
- campo novo `GastoLocalExtraido.data: DiaMesAno?`. `temAlgoUtil` **não** muda (data sozinha não conta) e `LancamentoGasto.ler` **não** a aplica nesta fase (§9).

**Nome da loja** (`encontrarTitulo`):

- linhas de ruído novas (palavra inteira): `danfe`, `nfc`, `nfce`, `nf-e`, `documento`, `auxiliar`, `consumidor`, `via`, `eletronica`, `eletronico`, `cupom`, `fiscal`, `sat`, `cnpj`, `cpf`, `ie`, `im`;
- se há uma linha com `cnpj` nas 12 primeiras, o título é a linha "com cara de nome" **mais próxima acima dela** (razão social); sem `cnpj`, a primeira como hoje;
- tirar sufixo societário do fim (`ltda`, `s/a`, `sa`, `me`, `epp`, `eireli`, `ss`) antes de formatar; continua `prefix(40)` e a capitalização de `formatarTitulo`.

Categoria: não muda (`inferirCategoria`), mas passa a receber as linhas já agrupadas.

## 6. Medida de acerto

Um "caso" é uma nota: lista de `TrechoOCR` (como o motor devolveu) + gabarito `{ valor, data?, loja_contem }`.

Métricas por campo (valor, data, loja):

- **acertou** (igual ao gabarito; loja: o gabarito, normalizado, está contido no título normalizado),
- **vazio** (devolveu `nil`),
- **errou** (devolveu algo diferente).

A que mais importa é **errou** do valor: meta **0 regressões** em relação à linha de base e **errou ≤ 5 %** nas notas reais. `acertou` do valor deve subir; "vazio" pode subir (é o preço de não chutar).

Dois conjuntos:

1. **Sintético, no repositório (CI):** `SoftSpendTests/Fixtures/NotasSinteticas/*.json`, escritas à mão, 20 casos cobrindo cada regra das §3–§5 (nota com troco, tributos aproximados, "valor pago" de dinheiro, total sem rótulo repetido, cabeçalho de NFC-e, trechos fora de ordem, data de validade, etc.). Os mesmos JSON vão para o Android (§8) — contrato único.
2. **Real, só local (nunca no CI):** `MedidaNotasReaisTests` (e equivalente no Android) lê a pasta indicada pela variável de ambiente `SOFTSPEND_NOTAS_DIR`; sem a variável, o teste é pulado. Cada nota é um `.json` (trechos + gabarito) que o app em **DEBUG** gera pelo botão "Copiar leitura (JSON)" (`#if DEBUG`, não existe no app da loja). O teste imprime só **contagens e o nome do arquivo** dos que erraram — nunca o texto da nota.

Ordem obrigatória: primeiro rodar o conjunto sintético e o real com o código **atual** (linha de base, registrada no PR), depois com o novo.

## 7. Privacidade (regra rígida)

- As **fotos** e os **JSON de notas reais** ficam em `C:\Users\joaof\Documents\SoftSpend-notas` (ou no Mac) e **nunca** entram em repositório, PR, issue, log de CI ou conversa com o Devin. O `.gitignore` do app ganha `SoftSpend-notas/` e `*.nota-real.json` por segurança.
- O que vai ao repositório são só **fixtures sintéticas**: escritas à mão, com nomes e CNPJ inventados (`00.000.000/0001-00`), nenhum CPF, nenhuma chave de acesso de 44 dígitos, nenhum nome de pessoa, nenhum final de cartão. Podem imitar o **formato** de uma nota real (ordem das linhas, rótulos, posições), nunca copiar o texto dela.
- Nada disso muda o que o app envia ao servidor: a leitura local roda inteira no aparelho.

## 8. Android

O repositório do Android não está neste PC e não foi lido; a primeira tarefa dele é **achar** onde a leitura local fica (provável ML Kit Text Recognition) e dizer no PR se a estrutura bate com o iOS. Depois, espelhar as três camadas e usar **os mesmos JSON sintéticos** (copiados para os `test/resources`). Diferenças esperadas: ML Kit dá `Text.Line`/`Element` com `boundingBox` em pixels, origem em cima (`y` já cresce para baixo); agrupar a partir dos **elementos** (ou das linhas do ML Kit, se na medição elas já juntarem rótulo e valor — decidir pelos números, não por palpite). Só entra depois que o iOS (T1 a T3) estiver na main, para a regra estar fechada.

## 9. Para o usuário decidir

1. **Usar a data da nota?** Uma nota de 3 dias atrás cai em outro dia da viagem. Nesta spec a data é só lida e medida. Aplicar no formulário muda o fluxo (qual dia recebe o gasto) e é decisão de produto.
2. **Quem gera os JSON das notas reais?** O Vision só roda no iPhone/Mac. Sem Mac, a medida real do iOS não roda; a alternativa é gerar os JSON pelo app Android (emulador, no Windows) e medir primeiro lá.

## 10. Tarefas (ordem e dependências)

- **T1** (iOS, paralela) `TrechoOCR` + `AgrupadorDeLinhas` + ligação no `ComprovanteOCRLocal` + testes da §3.
- **T2** (iOS) Escolha do total (§4) em `InterpretadorComprovante` + `Fixtures/NotasSinteticas` + `MedidaDeAcerto` (conjunto sintético) + testes. Ajustar os testes antigos que esperavam "maior valor".
- **T3** (iOS, depois da T2: mesmo arquivo) Data e nome da loja (§5), `GastoLocalExtraido.data`.
- **T4** (iOS, depois da T3) Botão DEBUG "Copiar leitura (JSON)" + `MedidaNotasReaisTests` pulado sem a variável + `.gitignore`.
- **T5** (Android, depois da T3) Espelho das camadas 1 a 3 com os mesmos JSON.
