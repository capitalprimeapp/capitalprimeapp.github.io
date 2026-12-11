# Capital Prime para computador

Programa (Windows) que abre o mesmo sistema do site, **mesmo sem internet**.

- Os arquivos do sistema ficam dentro do programa; o que for salvo sem internet fica guardado no computador e é enviado ao servidor (Supabase) quando a internet volta.
- Atualização: cada vez que o sistema muda de versão no GitHub, o workflow `desktop.yml` gera um instalador novo em *Releases*. O programa instalado verifica sozinho e atualiza.
- Para testar no computador de desenvolvimento: `cd desktop && npm install && npm start`.
