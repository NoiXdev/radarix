## [1.4.0](https://github.com/NoiXdev/radarix/compare/v1.3.1...v1.4.0) (2026-12-02)

### Features

* keep GitHub's refresh token and expiry ([db6e67d](https://github.com/NoiXdev/radarix/commit/db6e67dcabbdcc186108ad5bd999142b90b6354a))
* renew the GitHub token before it expires ([6fa3de8](https://github.com/NoiXdev/radarix/commit/6fa3de8aa55547a9a964f38e4c9bef922fdcb807))

### Bug Fixes

* keep the refresh token on github.com and out of descriptions ([60cd3e9](https://github.com/NoiXdev/radarix/commit/60cd3e92156eafb6c89baf51808e5de04387437a))

## [1.3.1](https://github.com/NoiXdev/radarix/compare/v1.3.0...v1.3.1) (2026-12-01)

### Bug Fixes

* log why an account needs a new sign-in and count Add account as one ([74bfa1f](https://github.com/NoiXdev/radarix/commit/74bfa1f2298a2d9b9a65efce589aa57b05302533))

## [1.3.0](https://github.com/NoiXdev/radarix/compare/v1.2.0...v1.3.0) (2026-11-25)

### Features

* add French and Polish translations ([d18c319](https://github.com/NoiXdev/radarix/commit/d18c319dd3957bf5214e6c78fb503d028581733f))
* keep repository stats from the listing ([af32659](https://github.com/NoiXdev/radarix/commit/af32659e1b1937c6a2d0baa384f35c13fc3f2064))
* load repository insights in one GraphQL query ([d231427](https://github.com/NoiXdev/radarix/commit/d2314271d2d98ae28e1817537de56d3029daccc7))
* repository info window ([38d814b](https://github.com/NoiXdev/radarix/commit/38d814b77d32b3fa0e99dafd6d0972e861ddacab))
* repository insights for the owning account ([82ad811](https://github.com/NoiXdev/radarix/commit/82ad811e0b98c487a5a937a320d0a8cc67c2949a))
* repository overview window ([b51ff0f](https://github.com/NoiXdev/radarix/commit/b51ff0f0f3e2fa946b6fe74561431fa0950bdfd6))

### Bug Fixes

* address final review of repository info ([df5185e](https://github.com/NoiXdev/radarix/commit/df5185eeb68c0b2d87e8ead83049e6b130952c17))
* confirm a rejected sign-in before asking to sign in again ([b3cf164](https://github.com/NoiXdev/radarix/commit/b3cf164bddf4da2aea84e7f94043a39dfa6811d7))
* give debug builds their own keychain entry ([e27a007](https://github.com/NoiXdev/radarix/commit/e27a007f5a1184fc6e6e387fcb1055398d01ca5d))
* leave new stars out when GitHub hides the stargazer list ([11f463d](https://github.com/NoiXdev/radarix/commit/11f463da54e4e4bd67b067334c28425281bedb1f))
* let the device-flow sheet track its own sign-in ([8b93e47](https://github.com/NoiXdev/radarix/commit/8b93e47922d7d3be54772693f39c660cbfc1fb31))
* mark a cut-off insights count as at least ([cc17256](https://github.com/NoiXdev/radarix/commit/cc17256a82591e948ed6713886a3255a9450dd5b))
* retry a sign-in the keychain could not read ([9149eb4](https://github.com/NoiXdev/radarix/commit/9149eb474932f3a0d08fe53f926233c75eaa8884))
* tell period labels from current counts, wrap the info error line ([46c812a](https://github.com/NoiXdev/radarix/commit/46c812aa35304282313986399c8cbf2c318d8ade))

## [1.2.0](https://github.com/NoiXdev/radarix/compare/v1.1.0...v1.2.0) (2026-11-24)

### Features

* add assign and unassign buttons ([32f954e](https://github.com/NoiXdev/radarix/commit/32f954e8788ae89fcfdceabaaf1e018aed78066a))
* add the 1.2 settings ([3cf2065](https://github.com/NoiXdev/radarix/commit/3cf2065ba44d04d442e3ab89f46c0eb3c16740b9))
* assign and unassign the viewer on GitHub ([d40e21a](https://github.com/NoiXdev/radarix/commit/d40e21a84078ce0945b22d98390efe6e328646b3))
* refresh a single repository from its context menu ([7a52b4f](https://github.com/NoiXdev/radarix/commit/7a52b4f0ea43aa62549c6a6f7a41c01f1462b845))
* show the description in the sidebar if chosen ([e63065f](https://github.com/NoiXdev/radarix/commit/e63065fd8f59ce71d487d69f64fbbcae52344267))
* start in the background, hide from the Dock, run once per user ([22ad4c2](https://github.com/NoiXdev/radarix/commit/22ad4c2284d68d89043f14d7343acd9cfda6bf43))

### Bug Fixes

* break the tie when two copies start together ([afbe4ba](https://github.com/NoiXdev/radarix/commit/afbe4bab2a5452f6aa474c93e7b4ff3ec29b6430))
* guard the description load against late results ([24d30fe](https://github.com/NoiXdev/radarix/commit/24d30fe9a609932fe66006ea057f3a10b66f41bd))
* show assign failures from the context menu ([1e20fb7](https://github.com/NoiXdev/radarix/commit/1e20fb75e5fcfeb9e55e608ef00cc70dd1fadf1d))

## [1.1.0](https://github.com/NoiXdev/radarix/compare/v1.0.0...v1.1.0) (2026-11-24)

### Features

* fetch an item's rendered description ([8e161f6](https://github.com/NoiXdev/radarix/commit/8e161f6786672138a4d8a764e1af11a02a182f8f))
* give the widget snapshot what filters need ([375bafe](https://github.com/NoiXdev/radarix/commit/375bafede9d1e193342f1d8119771413c18268fe))
* group the All list by repository ([ea1a035](https://github.com/NoiXdev/radarix/commit/ea1a035b59185e14795dd9739d1a47f5fcdfab3c))
* keep the list filters across launches ([867c8c6](https://github.com/NoiXdev/radarix/commit/867c8c652cc5a9a4d614cd63f5bd96e353bd6e3b))
* let each widget filter what it shows ([95c113f](https://github.com/NoiXdev/radarix/commit/95c113fe6960d92fdf9d5b89660857f6cfe868de))
* show an item's description in its own window ([d952e49](https://github.com/NoiXdev/radarix/commit/d952e4964fdbbbf15fa84f27c197b615174b35d7))
* split the sidebar counts into pull requests and issues ([a0471c7](https://github.com/NoiXdev/radarix/commit/a0471c7fd880b37eedcbc2de853469e3dcfb5dd1))

### Bug Fixes

* mark a truncated repo's widget badges ([84f0823](https://github.com/NoiXdev/radarix/commit/84f08238a3160b1193428447d94fdaf7ac17da7e))
* pluralize the kind badge accessibility labels ([c684439](https://github.com/NoiXdev/radarix/commit/c6844397b50da517ddfeafa02ef651324ad68698))
* **radarix:** open fragment links in the description on the item's page ([7126521](https://github.com/NoiXdev/radarix/commit/712652100702e72d3d42fde56c54a723c71d3fc8))
* **radarix:** remove File > New from the description window group ([f79b6a6](https://github.com/NoiXdev/radarix/commit/f79b6a684f3ed0410818dcef96ef3574a6514758))
* **radarix:** scroll to a deep-linked item when grouped All swaps the list ([b9de885](https://github.com/NoiXdev/radarix/commit/b9de885a1d1a0fca7e75c6f26af00d4dd2244b27))

## 1.0.0-rc.2 (2026-11-24)

## 1.0.0-rc.1 (2026-11-24)

### Features

* **app:** add main window with sidebar and grouped layouts ([c4465a3](https://github.com/NoiXdev/radarix/commit/c4465a3688baf8c0d4531949b332de47d043dd8a))
* **app:** add settings for sign-in, repositories and general options ([fd65a89](https://github.com/NoiXdev/radarix/commit/fd65a8966f821e189a4b2f203ce5b83c3e0d7ffa))
* **app:** add the app icon and menu bar glyph ([738b711](https://github.com/NoiXdev/radarix/commit/738b7117d0689106ef29792c70964c18fb3c5aca))
* **app:** add the menu bar extra ([2fed4a9](https://github.com/NoiXdev/radarix/commit/2fed4a9ec69842018363ae77df338c05bd34eed7))
* **app:** keep running in the background, handle deep links, open at login ([07e05fd](https://github.com/NoiXdev/radarix/commit/07e05fd07d7dd1328c46acc9a193741f53f37d3c))
* **app:** post notifications for new items ([84b7fac](https://github.com/NoiXdev/radarix/commit/84b7facabfa2cbae743d3ad5383e0d51b0556b59))
* **app:** show offline banner ([5b4c02b](https://github.com/NoiXdev/radarix/commit/5b4c02bf7cd494bc423b10339f84c451b3bd5a85))
* harden sign-in errors and reset before OAuth ([abb1115](https://github.com/NoiXdev/radarix/commit/abb111560ff36ca900c97ec32cff8b40af852c61))
* **kit:** add deep links and the widget snapshot ([328ea44](https://github.com/NoiXdev/radarix/commit/328ea44c3fd05adcf194257c25b49424edd2e34d))
* **kit:** add filtering and the app controller ([9371a69](https://github.com/NoiXdev/radarix/commit/9371a69433892e39caabfbb41ea6e7bed8c548dd))
* **kit:** add GitHub endpoints for owners, repos, items and activity ([a882a3b](https://github.com/NoiXdev/radarix/commit/a882a3b9f675b6ccd2764fd252fcb73881df0c03))
* **kit:** add GitHub HTTP client with ETags, pagination and rate limit ([bcafa4e](https://github.com/NoiXdev/radarix/commit/bcafa4e59c9e6c403eaf4460aa4d6b4f6cb9dd32))
* **kit:** add item model and new/updated/seen rules ([90dc872](https://github.com/NoiXdev/radarix/commit/90dc872db253f6ab3eee1cbfc744227e0c146681))
* **kit:** add keychain credential store and GitHub device flow ([6a637b3](https://github.com/NoiXdev/radarix/commit/6a637b3dc2dd8330bfb817db3b4aa20f813db38f))
* **kit:** add settings, persistence and repo resolution ([c6d1148](https://github.com/NoiXdev/radarix/commit/c6d1148c80cc9b4111f00bf4d2f18e3bb2f50e75))
* **kit:** add sync engine with baseline, conditional fetch and activity checks ([dbca21b](https://github.com/NoiXdev/radarix/commit/dbca21b14557b41bdabf88560184fa3db6798f16))
* **kit:** check GitHub for a newer release ([e44ccb3](https://github.com/NoiXdev/radarix/commit/e44ccb3c1cae680994cea8cde9f2f4be9bfd094a))
* **kit:** decode persisted files tolerantly and version them ([1f1e71c](https://github.com/NoiXdev/radarix/commit/1f1e71cdc12482f256a4639e551c151c830a5ff0))
* **kit:** one widget snapshot across all accounts ([0c515e4](https://github.com/NoiXdev/radarix/commit/0c515e4fe738b99c806eb3b15e75aee672452a26))
* **kit:** persist an account list and resolved repos ([7c460ea](https://github.com/NoiXdev/radarix/commit/7c460ea1cd60e677b9c149d66c2ee9249727df32))
* **kit:** plan notifications from a sync report ([308b376](https://github.com/NoiXdev/radarix/commit/308b376a5da0e32520858fb93aa0e1c6a78df074))
* **kit:** report offline and rate-limit problems before sync ([f03208f](https://github.com/NoiXdev/radarix/commit/f03208f18c3ad66fb26e0c39cd93a7c5ed526c16))
* **kit:** watch several GitHub accounts in one workspace ([f7f082e](https://github.com/NoiXdev/radarix/commit/f7f082ed5ce7ce3b9e0a05c5c81828325861e026))
* manage several accounts in settings ([efdda6a](https://github.com/NoiXdev/radarix/commit/efdda6aa4dd7fe58fad329580b8fe860aa493b41))
* show every account in the main window and menu bar ([b2c2da6](https://github.com/NoiXdev/radarix/commit/b2c2da6a30a8f0c60ab061f64c8788ed9b076b75))
* show when a newer Radarix is available ([426bff3](https://github.com/NoiXdev/radarix/commit/426bff34c747e3107687f933b3f878177ed4d323))
* **widget:** add the overview widget in three sizes ([4ad5f22](https://github.com/NoiXdev/radarix/commit/4ad5f22fdf4084226bc9bb48166f16d327e7c390))
* **widget:** show accounts that need sign-in ([17b335b](https://github.com/NoiXdev/radarix/commit/17b335bc3f0b9119d25c8819b790674e60396c3e))

### Bug Fixes

* align account headers, menu bar count and Watched via with the account rules ([9cb6400](https://github.com/NoiXdev/radarix/commit/9cb6400cc5a4d4abdf00a165553d262f93e53ac5))
* **app:** close the device-flow sheet once sign-in succeeds ([4b58255](https://github.com/NoiXdev/radarix/commit/4b582557885fa7087dc7edd7610027b6a27db341))
* **app:** detect a launch at login from the open-application event ([4800184](https://github.com/NoiXdev/radarix/commit/4800184b55812ff17e1e664bd5a1aeba1e18b33f))
* **app:** improve contrast on updated badges ([4233e3e](https://github.com/NoiXdev/radarix/commit/4233e3ecb9eca2bcb824765d97d37da12aa7b35e)), closes [#F5A524](https://github.com/NoiXdev/radarix/issues/F5A524) [#0B1524](https://github.com/NoiXdev/radarix/issues/0B1524)
* **app:** make the menu bar glyph read as a node graph ([a9a877d](https://github.com/NoiXdev/radarix/commit/a9a877dedae27683cab94247dd736c85839973fd))
* **app:** open one window on a link launch ([101fe7a](https://github.com/NoiXdev/radarix/commit/101fe7a9a56999702d374b2a58108a28079b1fbd))
* **app:** select an item from a link only while it is listed ([87f736c](https://github.com/NoiXdev/radarix/commit/87f736cf6f8094d747a8319dd7ff15b49132b7ce))
* **app:** show one grant-access link per organization ([0bd349a](https://github.com/NoiXdev/radarix/commit/0bd349ae66232022918047a1c026a464cb3fad72))
* **app:** write "Repositorys" in the German access hint ([d8d9b92](https://github.com/NoiXdev/radarix/commit/d8d9b9234e2b7ed4115a89a7e01f4d6e4ced018d))
* avoid a Swift 6.3 compiler crash in the general settings ([942bc04](https://github.com/NoiXdev/radarix/commit/942bc0413b39b5a57c36f5a50d3f351595e815fd))
* clear pending links and notifications on sign-out and reset ([8615f24](https://github.com/NoiXdev/radarix/commit/8615f241f2646f39ba8ec3d7f9dbfc6b7d067bcc))
* fall back to Application Support when the app group is not writable ([5244e8c](https://github.com/NoiXdev/radarix/commit/5244e8cf678471b7bbadd54508da39f69c016e5a))
* keep the update check in step with a reset ([fab835c](https://github.com/NoiXdev/radarix/commit/fab835cf2f77d678dc8c2be7f12c44b641e0aef9))
* **kit:** carry sync state on re-sign-in and assign ownership at restore ([f0cc977](https://github.com/NoiXdev/radarix/commit/f0cc97796db2df9ab31d2c41e0b40fb2e0225c85))
* **kit:** commit ETags only after complete fetches and stop sync on cancellation ([318e89f](https://github.com/NoiXdev/radarix/commit/318e89f1b4573b7d351ce3a3c250460f3d7f1f3c))
* **kit:** decode issues from deleted accounts ([abb921d](https://github.com/NoiXdev/radarix/commit/abb921d8e98592b035a29c3fb874e1e581429724))
* **kit:** end the session when a reset fails halfway ([05d8c42](https://github.com/NoiXdev/radarix/commit/05d8c42bffb6090faf6fce6c3e61fa8801618cc8))
* **kit:** forget conditional state when sync discards repo work ([2b25c3f](https://github.com/NoiXdev/radarix/commit/2b25c3ff7394a09eef8fc82ee3c9e893617d2216))
* **kit:** keep an account whose credential fails to load ([4f3356c](https://github.com/NoiXdev/radarix/commit/4f3356ca040fbc04b7dea86f5911594cded7e24a))
* **kit:** keep API responses out of the URL cache ([300abf4](https://github.com/NoiXdev/radarix/commit/300abf40eda45e3907fea6c533113d92211d04a1))
* **kit:** keep the widget's sync time across launches ([062b5a8](https://github.com/NoiXdev/radarix/commit/062b5a8d1b7f9d27090e1325a01c20962bbc7584))
* **kit:** reload widgets only when the snapshot changed ([aeadc77](https://github.com/NoiXdev/radarix/commit/aeadc77a8dc885684984f2904e8584061eb1e9f7))
* **kit:** set the last sync time only after a completed sync ([cd0d400](https://github.com/NoiXdev/radarix/commit/cd0d4000184c6b003fd6f4d5ee626a3c9bada25a))
* **kit:** sort paged lists by update time ([3923a72](https://github.com/NoiXdev/radarix/commit/3923a72ecb77de664da37420a9fee9945d69c393))
* match the German spelling of the empty search hint ([7725bf0](https://github.com/NoiXdev/radarix/commit/7725bf08644e2b4956d8e5434f0a1b1108d2ff91))
* open only github.com release pages from the update check ([1adfe61](https://github.com/NoiXdev/radarix/commit/1adfe61c9955efcf6ff8aa287bdeb9eec58b27d9))
* say so when adding an account lands on one already in the list ([32066c5](https://github.com/NoiXdev/radarix/commit/32066c559b4e13c4b3e99420ce7ff95d3dc3d9e2))
* show only the refresh icon in the main window toolbar ([060f9bf](https://github.com/NoiXdev/radarix/commit/060f9bf0b31cc55ec49b15d44213db087df6a0fd))
* widen the widget staleness window ([ddcd749](https://github.com/NoiXdev/radarix/commit/ddcd749a8555027f9aafcec35e8a26cee47d3c2c))
* **widget:** compact relative times and owner fallback ([1f8cddd](https://github.com/NoiXdev/radarix/commit/1f8cddd6ec1a21543c52b568f32e24aaa2ae406f))
* **widget:** show how old the data is ([a06c7a8](https://github.com/NoiXdev/radarix/commit/a06c7a8163196a4171dabb3203fe6daba894a82a))
