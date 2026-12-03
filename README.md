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

O registro de horas usa Supabase para autenticação individual e armazenamento compartilhado. **Importante: esta branch contém a integração e o esquema SQL, mas não cria nem conecta automaticamente um projeto Supabase. Até que um projeto seja criado e conectado, a gestão de horas permanece inativa e a escala antiga continua funcionando. Nenhum apontamento é salvo localmente como se estivesse sincronizado.**

O projeto **Escala Videografismo** já foi provisionado na organização **Greencave Creative Hub**, região **São Paulo (sa-east-1)**. O schema e as políticas de segurança foram aplicados por migrações no banco. A aplicação usa apenas a chave publicável no navegador; a chave secreta/service_role não é utilizada no cliente.

### 1. Criar o projeto e as tabelas

1. O projeto Supabase já está provisionado e o schema versionado em [`supabase/schema.sql`](supabase/schema.sql) já foi aplicado.
2. Para recriar o ambiente em outro projeto, aplique esse arquivo pelo SQL Editor ou por migração, conferindo antes as configurações de Auth e Realtime.
3. Em **Authentication → Providers**, mantenha habilitado o provedor de e-mail. Defina a confirmação de e-mail conforme a política da empresa.

### 2. Configurar a URL e a chave pública

1. Entre na plataforma com a conta **Gestor da escala**.
2. Vá a **Exportar → Gestão de horas e demandas → Conectar banco de horas**.
3. Informe a **Project URL** e a chave **anon/publishable** do projeto Supabase.
4. Salve e publique a escala em **Exportar → Publicar agora**.

A chave anon/publishable é própria para uso no navegador. **Nunca informe a chave `service_role`**. A proteção dos dados fica nas políticas RLS criadas pelo SQL.

Após a execução do esquema, as tabelas necessárias ficam habilitadas na publicação `supabase_realtime`. Apontamentos, projetos e status de fechamento são atualizados nas sessões conectadas sem precisar publicar o GitHub novamente.

### 3. Criar o primeiro gestor de horas

A primeira conta gestora precisa ser provisionada uma única vez pelo SQL Editor, pois não existe um cadastro público que permita alguém se tornar gestor.

1. Abra **Horas** na plataforma e crie a conta de e-mail que será a gestora. Confirme o e-mail, se a confirmação estiver habilitada.
2. No Supabase, abra **Authentication → Users** e confirme o e-mail da conta.
3. No SQL Editor, execute o comando abaixo, substituindo o e-mail:

```sql
insert into public.staff_profiles (email, person_id, role)
values ('gestor@empresa.com', null, 'manager')
on conflict (email) do update
set person_id = null, role = 'manager';
```

4. Volte à plataforma e entre em **Horas** com esse e-mail e senha.

A conta gestora de horas é independente do perfil **Gestor da escala**. Assim, é possível dar acesso aos relatórios sem conceder permissão para alterar folgas, plantões ou férias.

### 4. Vincular os colaboradores

Depois que o primeiro gestor de horas estiver autenticado:

1. Em **Horas → Acessos da equipe**, informe o e-mail corporativo da pessoa e selecione o colaborador correspondente em **Pessoas**.
2. A pessoa abre **Horas**, cria a conta individual com esse mesmo e-mail e confirma o endereço, se solicitado.
3. Depois de entrar, a conta fica vinculada ao ID estável da pessoa na escala.

O colaborador só pode consultar, criar, editar e excluir os próprios apontamentos. O gestor de horas pode consultar os registros da equipe e administrar projetos e vínculos.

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
