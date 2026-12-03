# Escala 5×2 · Videografismo

Plataforma da escala de plantões, folgas e férias do departamento de Videografismo.

**Acesso:** abra o link do GitHub Pages deste repositório.

- **Colaborador:** clique em *Colaborador* para ver a escala, o calendário e as férias e baixar os PDFs.
- **Gestor da escala:** entre com a senha para editar e publicar.
- **Horas e demandas:** cada colaborador entra com uma conta individual (e-mail e senha). Gestores de horas administram projetos, vínculos e relatórios.

## Publicação da escala

1. Entre como **Gestor da escala**.
2. Na primeira vez em cada computador, vá em **Exportar → Configurar GitHub** e informe o repositório e o token.
3. Edite o que precisar. Cada alteração fica salva como **rascunho** automaticamente: no navegador e, com o GitHub configurado, também na branch `rascunho` deste repositório (criptografado com a senha do gestor).
4. O rascunho se acumula até a próxima publicação. Se duas edições mexerem no mesmo campo, vale a mais recente.
5. Clique em **Exportar → Publicar agora**. O `index.html` é atualizado no GitHub Pages.

## Ativar a gestão de horas e demandas

O registro de horas usa Supabase para autenticação individual, armazenamento compartilhado e sincronização em tempo real. A implementação foi preparada numa branch separada; a escala em produção continua na `main` até a aprovação e publicação do PR.

O projeto **Escala Videografismo** foi criado na organização **Greencave Creative Hub**, região **São Paulo (sa-east-1)**. O schema está aplicado e versionado em [`supabase/schema.sql`](supabase/schema.sql). A aplicação já contém a Project URL e somente a chave publicável. A chave `service_role` nunca é enviada ao navegador.

### 1. Requisitos de Auth antes do uso pela equipe

1. Em **Authentication → Providers**, mantenha o provedor de e-mail habilitado e a confirmação de e-mail ativa.
2. Em **Authentication → Emails → SMTP Settings**, configure um SMTP próprio da empresa. O SMTP padrão da Supabase é destinado a desenvolvimento e tem restrições para produção.
3. Em **Authentication → URL Configuration**, configure o **Site URL** e a **Redirect URL** para o endereço publicado da plataforma no GitHub Pages.

Sem SMTP próprio e URL de retorno correta, as mensagens de confirmação podem não chegar à equipe ou retornar ao endereço errado. Não coloque senhas SMTP, tokens ou chaves secretas no repositório ou no chat.

### 2. Publicar a integração

A Project URL e a chave publicável já estão como configuração padrão no código desta branch. Depois da aprovação do PR e do merge para `main`, o GitHub Pages publicará a versão integrada. Não é necessário cadastrar essas duas informações manualmente na interface.

A chave publicável é apropriada para uso no navegador porque todas as tabelas expostas têm RLS e as regras de acesso são aplicadas no banco. **Nunca use a chave `service_role` no HTML.**

As tabelas `time_entries`, `projects` e `period_closure_status` estão na publicação `supabase_realtime`. Alterações de dados são sincronizadas sem nova publicação do GitHub. Publicar continua necessário apenas quando o código da plataforma muda.

### 3. Provisionar o primeiro gestor de horas

Não existe cadastro público de gestores. O primeiro perfil precisa ser criado pelo SQL Editor depois de definir o e-mail corporativo que será o responsável:

```sql
insert into public.staff_profiles (email, person_id, role)
values ('gestor@empresa.com', null, 'manager')
on conflict (email) do update
set person_id = null, role = 'manager';
```

Depois disso, essa pessoa cria a conta em **Horas**, confirma o e-mail e entra com a senha escolhida. A conta gestora de horas é independente do perfil **Gestor da escala**.

### 4. Vincular os colaboradores

Depois que o primeiro gestor estiver autenticado:

1. Em **Horas → Acessos da equipe**, informe o e-mail corporativo da pessoa e selecione o colaborador correspondente em **Pessoas**.
2. A pessoa abre **Horas**, cria a conta com esse mesmo e-mail e confirma o endereço.
3. Depois de entrar, a conta fica vinculada ao ID estável da pessoa na escala.

O colaborador consulta e altera apenas os próprios apontamentos. O gestor de horas administra projetos, vínculos, relatórios e fechamentos.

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
- Cada fechamento e reabertura gera um evento de auditoria com e-mail do gestor, data, hora e justificativa/observação.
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
