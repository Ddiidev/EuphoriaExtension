# Regras de linguagem

Os endereços abaixo são registros históricos da investigação do WEE. O [analisador público do editor](https://github.com/peberlein/WEE/blob/master/parser.e) e a documentação da distribuição ajudaram a interpretar os comportamentos. Desde a versão 0.2.0, o servidor é escrito em OpenEuphoria.

| Comportamento | Evidência do executável | No servidor |
| --- | --- | --- |
| Analisar texto aberto e arquivos em disco | parse 0x43fba0, parse_file 0x43fee0 | A versão aberta tem prioridade. O servidor compara o conteúdo em disco antes de reaproveitar a análise. As sugestões da biblioteca usam um índice por instalação. |
| Listar declarações e rotinas | get_declarations 0x444c50, get_subroutines 0x444d90 | Variáveis, constantes, rotinas, tipos e namespaces alimentam sugestões, navegação e a lista de símbolos. |
| Filtrar por namespace | get_declarations 0x444c50, get_decls 0x441d10 | Um qualificador restringe os resultados. O alias definido por include pode ser usado como prefixo. |
| Consultar diretórios de includes | parse_eu_cfg 0x433e20, suggest_includes 0x446c90 | Considera a pasta do arquivo, a raiz do projeto, opções -i de eu.cfg, caminhos configurados, EUINC e a instalação Euphoria. |
| Sugerir símbolos da biblioteca | walk_include 0x4461f0, suggest_includes 0x446c90, auto_complete_selection 0x41b5b0 | A busca por prefixo considera arquivos .e sem distinção de caixa na extensão e aceitar uma sugestão pode inserir o include. |
| Mostrar o argumento atual | get_subroutine_arguments 0x4450b0, parse_argument_position 0x447190 | O original começa no argumento 1 e avança com vírgulas entre expressões. O LSP converte o primeiro argumento para índice 0 e ignora vírgulas de estruturas aninhadas. |
| Apontar erros | parse_errors 0x450b00 | O servidor verifica literais, comentários, delimitadores e includes. O parser do `eui` complementa a verificação de sintaxe durante a edição. |

A análise considera parâmetros, rotinas e blocos como `if`, `for` e `while`. Ainda falta reproduzir a avaliação de diretivas condicionais, as regras de escopo de todos os blocos e os diagnósticos semânticos. O servidor lê os arquivos sem executar o código do projeto.

## Organização do servidor

- [server.ex](src/server.ex), [rpc.e](src/rpc.e) e [transport.e](src/transport.e) cuidam do ciclo de vida, envelopes JSON-RPC e enquadramento binário por Content-Length.
- [json.e](src/json.e) representa strings por bytes UTF-8. Objetos e arrays possuem marcadores distintos. `json:decode` devolve o estado e o valor ou erro. `json:get`, `json:set` e `json:encode` permitem ler, alterar e serializar.
- [lexer.e](src/lexer.e) e [language.e](src/language.e) produzem tokens e declarações com intervalos de bytes a partir de 1, fim exclusivo. [coordinates.e](src/coordinates.e) converte posições LSP em UTF-16 a partir de 0.
- [documents.e](src/documents.e) resolve includes. [lookup.e](src/lookup.e) considera visibilidade, qualificador e posição. [references.e](src/references.e) compara o caminho e a posição da declaração antes de incluir uma edição na resposta. A aplicação das edições fica com o cliente.
- [tools.ex](src/tools.ex) e [toolchain.e](src/toolchain.e) são executados em tarefas separadas. Cada build usa uma pasta de trabalho temporária para os artefatos intermediários. [project.e](src/project.e) resolve a entrada de uma pasta para execução, build e depuração.

No VS Code, [status.js](editors/vscode/status.js) mostra o estado do servidor e [lsp.js](editors/vscode/lsp.js) controla o processo. Cada processo ativo tem um único conjunto de provedores. Ao reiniciar, o cliente substitui os registros para o VS Code atualizar a estrutura do documento mesmo quando a consulta anterior falhou e o texto continua igual. O cliente pede `shutdown` e `exit`, encerra o processo se ele não sair em um segundo e espera o término antes de iniciar o substituto. Durante a troca, descarta os diagnósticos e as respostas antigas. Após `initialize`, envia `didOpen` com o texto atual de cada arquivo Euphoria aberto.

A partir da versão 0.3.3, [language.e](src/language.e) guarda a posição do início da declaração na lista de tokens, incluindo o modificador de visibilidade. Em `textDocument/hover`, [queries.e](src/queries.e) usa o documento da declaração resolvida para buscar os comentários adjacentes. A resposta em texto simples contém a assinatura em uma linha e, se houver documentação, uma linha em branco e o texto. O [cliente](editors/vscode/extension.js) realça a assinatura como código Euphoria e exibe o comentário como texto literal.

## Diagnósticos durante a edição

[server.ex](src/server.ex) envia um diagnóstico versionado em cada abertura e alteração. [language.e](src/language.e) reconhece literais soltos no início de instruções e preserva expressões válidas em atribuições, chamadas e continuações de linha. A resposta vazia remove marcações antigas. O cliente descarta respostas que já pertencem a outra versão do documento.

O módulo [syntax.e](src/syntax.e) agenda uma segunda análise se o documento estiver preenchido, sem erros imediatos e com a opção `nativeSyntaxCheck` ativa. Após 350 ms, o servidor inicia `eui -batch -test` sobre a versão em memória, em uma pasta temporária individual. A busca por includes usa os diretórios do LSP. O processo recebe apenas opções de verificação e caminhos de busca. O servidor continua atendendo consultas enquanto o interpretador analisa o arquivo. Uma nova edição ou o fechamento do documento cancela o trabalho anterior. Há um único processo de verificação por vez e um limite de dez segundos por tentativa.

O servidor lê somente o `ex.err` da verificação e só publica erros com posição no próprio documento. Converte a coluna do interpretador para o intervalo do token em UTF-16. Erros de arquivos incluídos e referências que dependem do programa chamador não são atribuídos ao documento atual. O interpretador consulta os includes salvos e pode parar na primeira falha. A pasta temporária é removida ao concluir ou cancelar a verificação.

## Testes unitários

O painel [Testes](editors/vscode/testing.js) agrupa por arquivo as asserções feitas com `std/unittest.e`. O comando `--discover-tests` do servidor usa [testing.e](src/testing.e) para ler o código sem executar o teste. A descoberta considera aliases, ignora comentários e strings e converte a posição de cada chamada para UTF-16. A identidade de um caso combina o nome e sua ocorrência no arquivo.

Ao executar, [testRunner.js](editors/vscode/testRunner.js) chama `eui -batch -d UNITTEST` com `-all -log` em uma pasta temporária por suíte. O arquivo inteiro roda uma vez, inclusive quando se escolhe apenas um caso. O comando `--test-results` lê o relatório estruturado `unittest.log` gerado pela biblioteca. Assim, o texto impresso pelo programa não altera o resultado. O editor acrescenta os casos gerados em tempo de execução, associa as falhas a linhas conhecidas e diferencia uma asserção que falhou de um programa interrompido antes de `test_report()`.

## Depuração no VS Code

A versão 0.3.0 acrescenta um processo DAP separado do LSP. O VS Code inicia [adapter.ex](src/adapter.ex) empacotado com `eubind`. Os dois protocolos reutilizam o JSON e o transporte binário com `Content-Length`, cada um em seu próprio processo. [debugger.js](editors/vscode/debugger.js) resolve as configurações do editor e registra o depurador.

1. [debug_launch.e](src/debug_launch.e) cria um arquivo temporário que carrega o suporte de depuração e inclui o programa original com rastreamento. O caminho retornado por `command_line()` corresponde ao arquivo de entrada. Chamadas explícitas a `eu:command_line()` continuam vendo a linha real do interpretador. O arquivo temporário é removido assim que o interpretador o processa.
2. [debug_process.e](src/debug_process.e) inicia `eui` em um Job no Windows e em um grupo de processos no Linux e macOS. A sessão captura a saída padrão e a saída de erro no Console de Depuração e redireciona a entrada padrão para `NUL` ou `/dev/null`. [debug_channel.e](src/debug_channel.e) mantém dois canais privados para controle e dados de inspeção.
3. [debug_runtime.e](src/debug_runtime.e) registra os callbacks da interface de depuração do OpenEuphoria 4.1 e associa instruções `STARTLINE` às rotinas e linhas rastreadas. [debug_breakpoints.e](src/debug_breakpoints.e) usa esse mapa para verificar os pontos. [debug_hook.e](src/debug_hook.e) aguarda o fim da configuração e trata paradas, retomadas e passos. Uma pausa solicitada durante a execução depende de o programa voltar a uma linha rastreada.
4. A pilha é reconstruída a partir das chamadas rastreadas e dos blocos privados ativos. [debug_values.e](src/debug_values.e) copia valores limitados de cada quadro sem assumir a propriedade dos objetos do programa. [debug_view.e](src/debug_view.e) apresenta variáveis locais, variáveis do arquivo e sequências, e invalida as referências de inspeção ao retomar.
5. No OpenEuphoria 4.1, `EXIT_BLOCK` libera os símbolos antes da parada em `end for`. A versão 0.3.1 identifica esse par de instruções e usa o callback de `DISPLAY_VAR` quando a última instrução do bloco é uma atribuição rastreada. Um passo que volta de uma chamada pode parar ali com a soma já realizada, sem disparar outra vez o breakpoint na linha. Quando não há esse callback, segue a próxima linha rastreada. No fechamento, variáveis já liberadas podem ser inspecionadas pela última cópia disponível, marcada `[last value]`. A cópia usa o símbolo do bloco e o quadro da chamada e expira ao mudar de linha.

O acesso à memória depende do layout do OpenEuphoria 4.1, em especial `include/euphoria/symstruct.e`, `source/symtab.h`, `source/execute.h` e `source/object.h`. Os pacotes usam o runtime x64 da plataforma de destino. Ao trocar o runtime, valide paradas, valores, recursão e encerramento com [tests/debug.js](tests/debug.js) e o host do VS Code.
