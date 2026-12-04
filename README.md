# Escala 5×2 · Videografismo

Plataforma da escala de plantões, folgas e férias do departamento de Videografismo.

**Acesso:** abra o link do GitHub Pages deste repositório.

- **Colaborador:** clique em *Colaborador* para ver a escala, o calendário e as férias e baixar os PDFs.
- **Equipe:** entre com seu código individual e senha. O acesso liberado depende do seu perfil.
- **Gestor da escala:** administra e publica a escala quando recebe essa permissão.
- **Gestor de horas e demandas:** administra projetos, apontamentos, fechamentos e relatórios quando recebe essa permissão.
- **Admin Master:** acesso único de controle integral; cria e administra todas as contas e permissões. Depois da ativação inicial, também entra com seu código individual e senha, como os demais usuários.

## Sincronização e publicação

A escala, as pessoas, as jornadas, as férias e os ajustes são armazenados no Supabase (tabela scale_state) e sincronizados em tempo real entre as sessões autenticadas. Gestores de escala salvam as alterações automaticamente; os demais usuários recebem as atualizações sem precisar recarregar ou publicar manualmente.

Os projetos, apontamentos e fechamentos de horas também usam Supabase e Realtime.

**Não é necessário clicar em “Publicar agora” para atualizar os dados da escala.** O antigo fluxo de publicação manual pelo navegador/GitHub era legado da arquitetura estática e não faz parte do fluxo operacional atual.

A publicação do **código da aplicação** é diferente: quando uma versão de código é aprovada e incorporada à branch main, o GitHub Actions publica automaticamente o GitHub Pages. Essa publicação não é iniciada pela tela Exportar.

## Ativar a gestão de horas e demandas

A gestão de horas usa Supabase para autenticação individual, armazenamento compartilhado e sincronização em tempo real. A implementação está na branch `feat/gestao-horas-demandas`; a versão publicada em `main` permanece intacta até a aprovação e publicação do PR.

O projeto **Escala Videografismo** está na organização **Greencave Creative Hub**, região **São Paulo (sa-east-1)**. O schema está aplicado e versionado em [`supabase/schema.sql`](supabase/schema.sql). A aplicação usa a Project URL e somente a chave publicável. A chave `service_role` fica exclusivamente no ambiente seguro das Edge Functions.

### Autenticação sem e-mail ou telefone

O acesso da equipe é feito por **código individual + senha**. Não é necessário cadastrar e-mail, telefone ou depender de SMTP. Internamente, o Supabase Auth utiliza um endereço técnico gerado a partir do código; esse endereço não é exibido nem solicitado ao usuário.

As contas não possuem cadastro público. O Admin Master cria os acessos e entrega as credenciais diretamente a cada pessoa.

### Primeiro acesso do Admin Master

1. Abra a plataforma publicada somente depois que a branch integrada for aprovada e publicada.
2. Na tela de entrada, selecione **Primeiro acesso · configurar Admin Master**.
3. Informe o código de configuração de uso único fornecido separadamente.
4. Defina seu nome, código individual e senha pessoal com pelo menos 12 caracteres.
5. Após a ativação, entre usando seu código individual e sua senha.

O código de configuração é armazenado no banco somente como hash, tem prazo de validade e só pode ser utilizado uma vez. Ele não deve ser salvo no repositório, no HTML ou em documentação pública.

O Admin Master tem controle integral e não pode ser bloqueado ou ter suas permissões alteradas pelo próprio painel de gestores.

### Administração de contas e permissões

Na área **Administração**, acessível pelo botão separado no canto superior direito, o Admin Master pode criar contas, vincular colaboradores às pessoas cadastradas, conceder permissões e administrar os acessos.

- **Gestor de escala:** pode administrar a escala.
- **Gestor de horas e demandas:** pode administrar projetos, vínculos, relatórios e fechamentos.
- **Gestor completo:** recebe as duas permissões.
- **Colaborador:** consulta a própria escala e registra os próprios apontamentos.

Ao criar uma conta, o sistema gera um código de acesso e uma senha temporária. A senha deve ser trocada no primeiro acesso. O Admin Master também pode alterar permissões, bloquear ou reativar contas e redefinir senhas.

### Publicação da integração

A Project URL e a chave publicável já estão configuradas como padrão no código. Não é necessário usar a opção antiga “Conectar banco de horas” na interface. A chave publicável é apropriada para uso no navegador porque as tabelas expostas têm RLS e as regras de acesso são aplicadas no banco.

A chave publicável é apropriada para uso no navegador porque todas as tabelas expostas têm RLS e as regras de acesso são aplicadas no banco. **Nunca use a chave `service_role` no HTML.**

As tabelas `time_entries`, `projects`, `period_closure_status` e `scale_state` estão na publicação `supabase_realtime`. Alterações de dados são sincronizadas sem nova publicação do GitHub. Publicar continua necessário apenas quando o código da plataforma muda.

## Regras do apontamento

- O colaborador clica em um dia de trabalho ou plantão da própria linha da escala e escolhe **Registrar demanda deste dia**.
- Pode adicionar mais de um projeto/demanda na mesma data.
- Projeto é escolhido no catálogo gerido em **Pessoas** ou **Horas e demandas**.
- A descrição da atividade é obrigatória; início e fim são opcionais, mas devem ser informados juntos.
- Intervalos sobrepostos para a mesma pessoa no mesmo dia são bloqueados também pelo banco.
- Projetos desativados deixam de aparecer em novos registros; o histórico permanece.
- O tempo total considera apenas registros que têm início e fim informados. Apontamentos sem horário continuam nos relatórios.

## Fechamento mensal

- A competência aparece como **aberta** ou **fechada** no painel Horas e demandas.
- Somente competências de meses já encerrados podem ser fechadas. O mês atual e meses futuros são recusados também pelo banco.
- O fechamento congela a quantidade de apontamentos, minutos informados, pessoas e projetos daquele mês.
- Depois de fechado, o mês não aceita inclusões, edições nem exclusões, nem mesmo pelo gestor.
- A reabertura é exclusiva do gestor de horas e exige justificativa com pelo menos 8 caracteres.
- Cada fechamento e reabertura gera um evento de auditoria com nome do responsável, data, hora e justificativa/observação.
- Ao reabrir, o snapshot do último fechamento é preservado. Um novo fechamento cria um snapshot atualizado.
- Colaboradores visualizam o estado da competência e apenas seus próprios totais. Snapshot consolidado da equipe e histórico de auditoria são exclusivos do gestor de horas.

O SQL serializa gravações e fechamento por competência para impedir que uma gravação concorrente passe enquanto o gestor fecha o mês. As políticas RLS e os gatilhos do banco aplicam as regras mesmo quando uma chamada não vem da interface.

### Testes automatizados

O workflow `.github/workflows/hours-validation.yml` executa:
- Checagem de sintaxe do JavaScript da aplicação.
- Instalação do esquema completo em PostgreSQL 16 limpo, com um adaptador mínimo da camada Auth do Supabase.
- Testes de RLS entre gestor e colaboradores, autoria, projetos inativos, intervalos sobrepostos, fechamento, reabertura, snapshot e auditoria.

Esses testes validam a lógica PostgreSQL e as políticas em ambiente isolado. Não substituem o teste final contra o projeto Supabase real, que também precisa validar configuração de Auth, URL/chave pública e sincronização com a plataforma publicada.

## Exportações

Em **Exportar** e em **Horas e demandas** estão disponíveis a planilha geral de apontamentos (.xlsx) e o PDF com a identidade visual da escala. O conteúdo respeita o período e os filtros selecionados.

## Token do GitHub (fine-grained)

Em *Settings → Developer settings → Personal access tokens → Fine-grained tokens*:

- **Repository access:** somente este repositório.
- **Permissions:** Contents: *Read and write* · Pages: *Read and write*.

O token fica salvo apenas no navegador do gestor e nunca é publicado. A branch `rascunho` é criada automaticamente na primeira edição; não mude o GitHub Pages para ela.

## Ativar o GitHub Pages

Em *Settings → Pages*, escolha **Deploy from a branch**, branch `main`, pasta `/ (root)`.
