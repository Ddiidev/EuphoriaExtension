# Euphoria LSP 0.3.5

Servidor de linguagem, adaptador de depuração e ferramentas de execução e build escritos em OpenEuphoria. Cada VSIX de Windows, Linux ou macOS (x64) inclui o servidor e o adaptador empacotados com `eubind`. O JavaScript conecta os provedores, o depurador e as tarefas à API do VS Code. O realce básico vem da gramática TextMate.

## Instalação

1. Baixe o VSIX da [página de releases](https://github.com/Ddiidev/EuphoriaExtension/releases) ou o artefato da [compilação](https://github.com/Ddiidev/EuphoriaExtension/actions/workflows/release.yml) correspondente ao seu sistema. Escolha `win32-x64`, `linux-x64` ou `darwin-x64` para Mac Intel. Se baixou o artefato do Actions, extraia o ZIP antes de selecionar o VSIX. No VS Code, abra **Extensões → … → Instalar do VSIX…** e selecione o arquivo. Recarregue a janela se solicitado.
2. Se você configurou `euphoriaLsp.serverPath` para a versão anterior, limpe esse campo para usar o servidor incluído.
3. Para depurar, instale o OpenEuphoria 4.1 com `bin/eui.exe` e `include/euphoria/debug/debug.e`. Na configuração de usuário, defina **Euphoria LSP › Euphoria Dir** ou deixe o interpretador no PATH. Use uma pasta de trabalho confiável. A instalação portátil 4.0.7 testada continua disponível para execução e build.

Exemplo de configurações de usuário para as duas instalações testadas no Windows. Os caminhos de GCC e Watcom apontam para as respectivas distribuições **do Euphoria**.

~~~json
{
  "euphoriaLsp.euphoriaDir": "C:/Euphoria",
  "euphoriaLsp.gccEuphoriaDir": "C:/Euphoria",
  "euphoriaLsp.watcomEuphoriaDir": "C:/OpenEuphoria-Watcom"
}
~~~

## Atalhos e comandos

| Atalho no editor Euphoria | Ação |
| --- | --- |
| Ctrl+Espaço | Completar nomes, namespaces e rotinas da biblioteca. Aceitar uma sugestão pode inserir o include. |
| F12 ou Ctrl+clique | Ir à declaração ou ao arquivo de um include. |
| Shift+F12 | Localizar referências. |
| F2 | Renomear a declaração e as referências resolvidas. |
| F9 | Adicionar ou remover um breakpoint na linha atual. |
| F5 | Iniciar a depuração ou continuar até o próximo breakpoint. |
| F10 | Avançar uma linha sem entrar nas chamadas. |
| F11 / Shift+F11 | Entrar na rotina ou voltar ao chamador. |
| Shift+F5 | Encerrar a depuração. |
| Ctrl+F5 | Executar com o interpretador no terminal integrado. |
| Ctrl+Shift+B | Gerar um executável com o modo configurado, inicialmente `bind`. |

## Testes unitários

Abra uma pasta com o [exemplo de subtotal](examples/t_subtotal.e) e clique no ícone de frasco **Teste** na barra de atividades. O painel lista os arquivos e as verificações escritas com `std/unittest.e`. Os nomes literais aparecem sem executar. Os nomes gerados em laços aparecem após rodar o arquivo. Clique na seta do arquivo ou de um caso para executar a suíte. Para executar todas as suítes, use a seta da barra do painel.

~~~euphoria
include std/unittest.e

function subtotal(sequence item)
    return item[2] * item[3]
end function

test_equal("Dois cadernos", 24, subtotal({"Caderno", 2, 12}))
test_equal("Quantidade zero", 0, subtotal({"Lápis", 0, 5}))
test_report()
~~~

Em `test_equal`, passe o nome, o valor esperado e o valor obtido nessa ordem. Para conferir uma falha, altere `24` para `25` e execute o teste. O editor mostra a diferença e realça a linha. Por padrão, `eutest -all` busca `t_*.e` na pasta atual. Para executar um arquivo específico, use `eui -batch examples/t_subtotal.e -all`.

A extensão também aceita nomes como `test_*.ex`, `*_test.ex` e `*_tests.ex`. O modo `t_c_*.e` para falhas esperadas é específico do `eutest`. Ao executar um caso pelo editor, o interpretador roda o arquivo completo uma vez. O arquivo de teste é salvo antes da execução. Salve também alterações em módulos incluídos. Uma pasta temporária por execução protege o `unittest.log` e o `ex.err` do projeto. Para localizar dados ao lado do teste, use `pathname(args[2])` de `std/filesys.e` após chamar `sequence args = command_line()`.

## Diagnósticos durante a edição

Ao abrir ou editar um arquivo Euphoria, o VS Code sublinha erros e os lista em **Problemas** (Ctrl+Shift+M). Isso funciona antes de salvar ou pressionar F5, inclusive em um documento sem nome com a linguagem Euphoria selecionada. Ao corrigir o texto, a marcação desaparece.

~~~euphoria
1 + "ola"               -- expressão solta, erro 0117
? 1 + "ola"             -- válido, exibe {112,109,98}
sequence s = 1 + "ola"  -- válido, guarda o resultado
~~~

O Euphoria soma 1 a cada código de caractere da sequência. Apenas a primeira linha deixa o resultado sem uso.

O servidor verifica o texto imediatamente. Se essa análise não encontrar erros, após 350 ms sem digitar ele pede ao `eui -batch -test` que verifique uma cópia temporária do texto. O programa não é executado e o `ex.err` do projeto fica intacto. Configure **Euphoria LSP › Euphoria Dir** com a pasta que contém `bin/eui.exe`. Para usar só as verificações internas, desative `euphoriaLsp.nativeSyntaxCheck`.

O interpretador costuma parar no primeiro erro. Nessa etapa, as alterações sem salvar valem para o arquivo em edição e os arquivos incluídos são lidos do disco. Erros que dependem dos valores em tempo de execução ainda podem surgir ao rodar o programa.

## Documentação ao passar o mouse

Passe o mouse sobre o nome na declaração ou em uma chamada. O editor mostra a assinatura e, logo abaixo, o comentário que vem imediatamente antes de `function`, `procedure` ou `type`.

~~~euphoria
-- Calcula o valor dos itens e imprime o total.
procedure calcular_total()
    -- ...
end procedure

calcular_total()
~~~

Use uma ou mais linhas com `--` ou um bloco `/* ... */` em linhas próprias. Uma linha em branco separa o comentário da declaração. Para separar parágrafos dentro do comentário, use uma linha com apenas `--`. Comentários no fim de uma instrução ficam de fora. Sem documentação, a dica mostra apenas a assinatura.

O texto também aparece para rotinas importadas com `include`. As edições em arquivos abertos aparecem na próxima consulta, mesmo antes de salvar.

## Reiniciar o Euphoria LSP

Com um arquivo Euphoria ativo, clique em **Euphoria LSP** à direita na barra de status e escolha **Reiniciar LSP**. Pela paleta de comandos (`Ctrl+Shift+P`), use **Euphoria: Reiniciar LSP** ou **Euphoria: Restart LSP**. O novo processo recebe os arquivos abertos, inclusive as alterações ainda não salvas. Se o programa estiver em depuração, ele continua na mesma sessão.

Passe o mouse sobre o nome para ver o estado do servidor. Se aparecer o ícone de aviso, abra **Mostrar saída** para consultar o erro. Caso o caminho configurado esteja incorreto, escolha **Usar servidor incluído nesta janela**. Essa escolha vale até recarregar a janela ou mudar o caminho. Para usar sempre o servidor do VSIX, deixe `euphoriaLsp.serverPath` vazio e reinicie o LSP.

## Depuração no VS Code

Para experimentar, abra [examples/depuracao.ex](examples/depuracao.ex), marque a linha 11 com **F9** e pressione **F5**. Na primeira parada, `item[1]` vale `"Caderno"` e `total` vale `0`. Use **F11** para entrar em `subtotal` e **Shift+F11** para voltar. O depurador mostra a linha 11 após a soma, com `total = 24` e `item` ainda ativo. A soma já foi executada uma vez.

Com **F10**, a linha 12 (`end for`) mostra o último valor de `item` com a indicação `[last value]`. O interpretador já liberou a variável. Essa cópia continua disponível em Variáveis e Inspeção até o próximo passo. Pressione **F5** para chegar à segunda iteração com `"Caneta"`. Repita a entrada e a saída da função para conferir `total = 36`. Ao sair do laço, `item` e `i` desaparecem do escopo.

1. Abra um arquivo salvo ou a pasta do projeto. Marque uma instrução com **F9** ou clique à esquerda do número da linha.
2. Pressione **F5**. A extensão salva os fontes Euphoria modificados do projeto. Também é possível iniciar pela paleta com **Euphoria: Debug**.
3. Na pausa, abra **Executar e Depurar**. Em **Variáveis**, expanda **Locals**, **Globals** ou uma sequência. Selecione outro quadro em **Pilha de chamadas** para ver os valores do chamador.
4. Em **Inspeção** ou no **Console de Depuração**, consulte nomes e índices a partir de 1, por exemplo `dados[2][1]`. Use **F10**, **F11** e **Shift+F11** para avançar. O botão de pausa interrompe o programa na próxima verificação em uma linha rastreada.

O F5 executa o fonte diretamente no `eui`, independentemente do modo de build. Dispensa GCC, Watcom e alterações no programa. A extensão usa as linhas rastreadas pelo interpretador. Um breakpoint numa linha sem instrução passa para a próxima linha executável do arquivo. Se não houver uma, ele fica sem verificação. Diretivas como `without trace` e chamadas a `trace(0)` no próprio programa podem impedir paradas.

O VS Code funciona sem `launch.json` com um arquivo Euphoria ativo. Para parar logo no início ou escolher uma instalação específica para depurar, use esta configuração opcional em `.vscode/launch.json`.

~~~json
{
  "version": "0.2.0",
  "configurations": [
    {
      "type": "euphoria",
      "request": "launch",
      "name": "Depurar Euphoria",
      "program": "${workspaceFolder}/src/main.ex",
      "cwd": "${workspaceFolder}",
      "euphoriaDir": "C:/Euphoria",
      "stopOnEntry": true
    }
  ]
}
~~~

Omitir `program` mantém a escolha automática de entrada. É possível passar `args` e `includePaths` na configuração de depuração. O console recebe a saída do programa e aceita consultas de variáveis durante a pausa. Para programas que precisam de teclado ou entrada padrão interativa, use **Ctrl+F5** no terminal. Esta versão depura uma linha de execução e suporta breakpoints simples. A inspeção é somente leitura, com até 128 quadros, 256 itens por sequência, oito níveis e 8.192 valores por pausa.

## Arquivo, projeto e build

Com um `.ex`, `.exw` ou `.exu` ativo, F5, Ctrl+F5 e build usam esse arquivo. Com um módulo como `.e` e uma pasta aberta, usam o projeto. Para sempre usar uma entrada específica, configure `entryPoint` em `.vscode/settings.json` na pasta do projeto. O exemplo a seguir usa código em `src` e módulos em `lib`.

~~~json
{
  "euphoriaLsp.entryPoint": "src/main.ex",
  "euphoriaLsp.buildMode": "gcc",
  "euphoriaLsp.includePaths": ["lib"],
  "euphoriaLsp.args": ["primeiro", "dois termos"]
}
~~~

Na paleta ou no menu de contexto, **Euphoria: Run File** e **Run Project** escolhem o alvo explicitamente. **Build File With…** e **Build Project With…** oferecem o modo para aquela execução. Arquivos Euphoria modificados na pasta são salvos antes da tarefa. A execução de arquivo usa a pasta do arquivo. A de projeto mantém a raiz como diretório de trabalho, mesmo com entrada em uma subpasta.

Sem entrada configurada, o projeto procura, em ordem, `main`, o nome da pasta, `src/main` e `src/<nome da pasta>`, com extensões `.ex`, `.exw` ou `.exu`. Depois tenta o único executável fonte na raiz. Se houver ambiguidade, informe a entrada ou use o comando de arquivo.

| `buildMode` | Ferramentas |
| --- | --- |
| `bind` | `eubind` incorpora o programa ao runtime do Euphoria. Dispensa compilador C. |
| `gcc` | `euc -gcc`, GCC disponível no PATH e `eu.a` compatível. |
| `watcom` | `euc -wat`, `eu.lib` compatível e Watcom em `WATCOM` ou na subpasta homônima da distribuição. |
| `auto` | Usa a configuração padrão do tradutor `euc`. |

O build gera um executável com o nome da entrada no diretório de trabalho. No Windows, ele tem extensão `.exe`. Os modos nativos utilizam o plano gerado pelo tradutor e chamam compilador e linker com argumentos separados. Um erro de compilação preserva o executável anterior. Os builds atuais são de console. Algumas combinações de aspas e barras invertidas no fim de argumentos são rejeitadas pelo interpretador Windows.

## Uso sem VS Code

O servidor funciona por entrada e saída padrão. Use o executável `dist/euphoria-lsp-0.3.5.exe --stdio` ou execute o fonte com OpenEuphoria 4.1. O adaptador DAP usa `dist/euphoria-dap-0.3.5.exe` ou `eui -batch src/adapter.ex` e requer os módulos de depuração em `src`. Para Zed, a integração preexistente em `editors/zed` aceita o caminho do executável em `lsp.euphoria-lsp.binary.path`. Apenas o adaptador do Zed usa Rust. A versão anterior do servidor foi preservada em `legacy/rust` e não participa da geração do VSIX.

~~~powershell
eui -batch src/server.ex --stdio
eui -batch src/tools.ex run C:/projeto --entry src/main.ex -- "dois termos"
eui -batch src/tools.ex bind C:/projeto/main.ex --out app.exe
eui -batch src/tools.ex gcc C:/projeto --eudir C:/Euphoria
eui -batch src/tools.ex watcom C:/projeto --eudir C:/OpenEuphoria-Watcom
~~~

O CLI também aceita `--include <pasta>` repetido. O servidor oferece sincronização completa, posições UTF-16, tokens semânticos, assinatura, símbolos, hover e diagnósticos durante a edição. As opções LSP de inicialização são `euphoriaDir`, `includePaths` e `nativeSyntaxCheck`.

## Validação e limites

Na raiz do projeto, com OpenEuphoria 4.1, Node.js e PowerShell 7:

~~~powershell
eui -batch tests/json_test.ex -all
eui -batch tests/language_test.ex -all
$env:EUPHORIA_LSP_TEST_DIR = "C:/Euphoria"
node tests/testing.js
node tests/protocol.js
node tests/debug.js
node tests/lsp-status.js
node tests/build.js gcc auto
$env:EUPHORIA_TOOLS_TEST_EUI = "C:/OpenEuphoria-Watcom/bin/eui.exe"
$env:EUPHORIA_TOOLS_TEST_EUDIR = "C:/OpenEuphoria-Watcom"
node tests/build.js watcom auto
pwsh -NoProfile -File editors/vscode/package.ps1
$env:EUPHORIA_LSP_SERVER = (Resolve-Path dist/euphoria-lsp-0.3.5.exe).Path
$env:EUPHORIA_DAP = (Resolve-Path dist/euphoria-dap-0.3.5.exe).Path
node tests/protocol.js
node tests/debug.js
$env:EUPHORIA_TEST_GCC = "C:/Euphoria"
$env:EUPHORIA_TEST_WATCOM = "C:/OpenEuphoria-Watcom"
pwsh -NoProfile -File tests/vscode-smoke.ps1
pwsh -NoProfile -File tests/vscode-smoke.ps1 -SingleFile
~~~

Os dois últimos testes instalam o VSIX em perfis temporários do VS Code e verificam o reinício do servidor e a depuração em um projeto e em um arquivo avulso. As variáveis `EUPHORIA_TEST_GCC` e `EUPHORIA_TEST_WATCOM` são opcionais. Sem elas, o teste de projeto verifica edição, execução, bind e depuração.

A análise é estática. F2 ignora comentários, strings e referências dinâmicas, e pode recusar símbolos ambíguos, nomes em conflito e símbolos da biblioteca instalada. Para encontrar consumidores fechados, abra a pasta do projeto. A busca percorre arquivos Euphoria de até 8 MiB e ignora pastas ocultas, dependências e saídas comuns. A avaliação de compilação condicional e de todos os escopos da linguagem é parcial. Veja [MECHANICS.md](MECHANICS.md).
